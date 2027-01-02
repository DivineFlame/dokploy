#!/usr/bin/env bash
# Launch an EC2 server with Dokploy installed. Run in AWS CloudShell (or anywhere the aws CLI is logged in):
#
#   bash launch-ec2.sh
#
# Safe to run again: it reuses the key pair, firewall, server and IP it made before (found by NAME).
# Settings can be changed with environment variables, e.g.  NAME=dokploy2 TYPE=t3.large bash launch-ec2.sh
set -euo pipefail

REGION="${REGION:-${AWS_REGION:-ap-south-1}}"   # Mumbai
NAME="${NAME:-dokploy}"
TYPE="${TYPE:-m7i.large}"                        # 2 vCPU, 8 GB RAM (Intel, x86). Grow later with resize-ec2.sh.
DISK="${DISK:-40}"                               # GB. Dokploy needs at least 30. Grow later with resize-ec2.sh.
SSH_CIDR="${SSH_CIDR:-}"                         # who may SSH in; default: this machine's address only
OPEN_DASHBOARD="${OPEN_DASHBOARD:-yes}"          # open port 3000 (the dashboard) to everyone until a domain is set
OPEN_M4AVATAR="${OPEN_M4AVATAR:-yes}"            # open the call ports M4Avatar needs (relay and live video)
WAIT_MINUTES="${WAIT_MINUTES:-15}"

export AWS_REGION="$REGION" AWS_DEFAULT_REGION="$REGION"
KEY="$NAME-key"; SGNAME="$NAME-sg"; PEM="$PWD/$KEY.pem"; STATE="$PWD/$NAME.env"
say() { printf '\n==> %s\n' "$*"; }
die() { printf '\nERROR: %s\n' "$*" >&2; exit 1; }

command -v aws >/dev/null || die "The aws CLI is not installed. Use AWS CloudShell, where it is ready."
command -v curl >/dev/null || die "curl is needed."
(( DISK >= 30 )) || die "DISK must be at least 30 GB for Dokploy."
ACCOUNT=$(aws sts get-caller-identity --query Account --output text 2>/dev/null) \
  || die "The aws CLI is not logged in. Run 'aws configure' or use AWS CloudShell."
say "Account $ACCOUNT, region $REGION, name '$NAME', server $TYPE"
OFFERED=$(aws ec2 describe-instance-type-offerings --location-type region \
  --filters "Name=instance-type,Values=$TYPE" --query 'InstanceTypeOfferings[0].InstanceType' --output text)
[[ "$OFFERED" == "$TYPE" ]] || die "$TYPE is not offered in $REGION. Pick another TYPE or REGION."
ARCH=$(aws ec2 describe-instance-types --instance-types "$TYPE" \
  --query 'InstanceTypes[0].ProcessorInfo.SupportedArchitectures' --output text)
if [[ "$ARCH" == *x86_64* ]]; then ARCH=amd64; elif [[ "$ARCH" == *arm64* ]]; then ARCH=arm64; else die "Unknown CPU type for $TYPE: $ARCH"; fi

# ---- 1. key pair -------------------------------------------------------------------------------
if aws ec2 describe-key-pairs --key-names "$KEY" >/dev/null 2>&1; then
  say "Key pair $KEY already exists"
  [[ -f "$PEM" ]] || echo "    (its private key file $KEY.pem is not in this folder; SSH needs the copy you saved earlier)"
else
  say "Creating key pair $KEY -> $KEY.pem"
  aws ec2 create-key-pair --key-name "$KEY" --key-type ed25519 \
    --query KeyMaterial --output text > "$PEM"
  chmod 400 "$PEM"
fi

# ---- 2. firewall (security group) ---------------------------------------------------------------
VPC=$(aws ec2 describe-vpcs --filters Name=is-default,Values=true --query 'Vpcs[0].VpcId' --output text)
[[ "$VPC" == vpc-* ]] || die "No default VPC in $REGION. Create one in the VPC console (Actions, Create default VPC)."
SG=$(aws ec2 describe-security-groups --filters "Name=group-name,Values=$SGNAME" "Name=vpc-id,Values=$VPC" \
  --query 'SecurityGroups[0].GroupId' --output text)
if [[ "$SG" != sg-* ]]; then
  say "Creating firewall $SGNAME"
  SG=$(aws ec2 create-security-group --group-name "$SGNAME" --description "Dokploy ($NAME)" \
    --vpc-id "$VPC" --query GroupId --output text)
else
  say "Firewall $SGNAME already exists ($SG)"
fi
[[ -n "$SSH_CIDR" ]] || SSH_CIDR="$(curl -fsS https://checkip.amazonaws.com | tr -d '[:space:]')/32"
open_port() {   # port cidr [protocol]; quiet when the rule is already there
  aws ec2 authorize-security-group-ingress --group-id "$SG" --protocol "${3:-tcp}" --port "$1" --cidr "$2" >/dev/null 2>&1 \
    && echo "    ${3:-tcp} $1 open to $2" || echo "    ${3:-tcp} $1 already open to $2"
}
open_port 22 "$SSH_CIDR"
open_port 80 0.0.0.0/0
open_port 443 0.0.0.0/0
[[ "$OPEN_DASHBOARD" == yes ]] && open_port 3000 0.0.0.0/0
if [[ "$OPEN_M4AVATAR" == yes ]]; then          # see M4Avatar's deploy/dokploy/README.md
  open_port 3478 0.0.0.0/0 udp
  open_port 3478 0.0.0.0/0 tcp
  open_port 49152-49200 0.0.0.0/0 udp
  open_port 50000-50099 0.0.0.0/0 udp
fi

# ---- 3. server ----------------------------------------------------------------------------------
ID=$(aws ec2 describe-instances \
  --filters "Name=tag:Name,Values=$NAME" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
  --query 'Reservations[0].Instances[0].InstanceId' --output text)
if [[ "$ID" == i-* ]]; then
  say "Server $NAME already exists ($ID)"
  aws ec2 start-instances --instance-ids "$ID" >/dev/null 2>&1 || true
else
  AMI=$(aws ssm get-parameter \
    --name /aws/service/canonical/ubuntu/server/24.04/stable/current/$ARCH/hvm/ebs-gp3/ami-id \
    --query Parameter.Value --output text)
  say "Launching $TYPE with Ubuntu 24.04 ($AMI), ${DISK} GB disk"
  USERDATA=$(mktemp)
  cat > "$USERDATA" <<'EOF'
#!/bin/bash
# Runs once, as root, on first boot. Log: /var/log/cloud-init-output.log
set -e
apt-get update -y
# 2 GB swap on servers under 8 GB RAM, so builds do not run out of memory
if [ ! -f /swapfile ] && [ "$(awk '/MemTotal/ {print $2}' /proc/meminfo)" -lt 8000000 ]; then
  fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile
  echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi
curl -sSL https://dokploy.com/install.sh | sh
echo "DOKPLOY INSTALL FINISHED"
EOF
  ID=$(aws ec2 run-instances --image-id "$AMI" --instance-type "$TYPE" \
    --key-name "$KEY" --security-group-ids "$SG" \
    --block-device-mappings "[{\"DeviceName\":\"/dev/sda1\",\"Ebs\":{\"VolumeSize\":$DISK,\"VolumeType\":\"gp3\",\"Encrypted\":true,\"DeleteOnTermination\":true}}]" \
    --metadata-options HttpTokens=required \
    --user-data "file://$USERDATA" \
    --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=$NAME}]" \
                         "ResourceType=volume,Tags=[{Key=Name,Value=$NAME}]" \
    --query 'Instances[0].InstanceId' --output text)
  rm -f "$USERDATA"
fi
say "Waiting for $ID to be running"
aws ec2 wait instance-running --instance-ids "$ID"

# ---- 4. fixed public IP -------------------------------------------------------------------------
ALLOC=$(aws ec2 describe-addresses --filters "Name=tag:Name,Values=$NAME" \
  --query 'Addresses[0].AllocationId' --output text)
if [[ "$ALLOC" != eipalloc-* ]]; then
  say "Reserving a fixed public IP"
  ALLOC=$(aws ec2 allocate-address --domain vpc \
    --tag-specifications "ResourceType=elastic-ip,Tags=[{Key=Name,Value=$NAME}]" \
    --query AllocationId --output text)
fi
aws ec2 associate-address --instance-id "$ID" --allocation-id "$ALLOC" >/dev/null
IP=$(aws ec2 describe-addresses --allocation-ids "$ALLOC" --query 'Addresses[0].PublicIp' --output text)

cat > "$STATE" <<EOF
REGION=$REGION
NAME=$NAME
INSTANCE_ID=$ID
SECURITY_GROUP=$SG
ALLOCATION_ID=$ALLOC
PUBLIC_IP=$IP
KEY_NAME=$KEY
EOF
say "Saved details to $NAME.env"

# ---- 5. wait for Dokploy ------------------------------------------------------------------------
say "Waiting for Dokploy at http://$IP:3000 (first install takes about 3-5 minutes)"
ready=no
for ((i = 0; i < WAIT_MINUTES * 3; i++)); do
  code=$(curl -s -o /dev/null -m 5 -w '%{http_code}' "http://$IP:3000" || true)
  if [[ "$code" =~ ^(2|3)[0-9][0-9]$ ]]; then ready=yes; break; fi
  printf '.'; sleep 20
done
echo
SSLIP="${IP//./-}.sslip.io"
if [[ "$ready" == yes ]]; then
  cat <<EOF

Dokploy is ready:  http://$IP:3000
  Use http:// (not https://) with :3000. A "404 page not found" on the plain address is normal until an app is deployed.
  Create the admin account now: the first person to open the page becomes the admin.

Next:
  - Free domain with no DNS setup: $SSLIP  (Dokploy: Settings, Web Server, Domain, with HTTPS)
  - Once the domain works over HTTPS, close the open dashboard port:
      aws ec2 revoke-security-group-ingress --region $REGION --group-id $SG --protocol tcp --port 3000 --cidr 0.0.0.0/0
  - SSH:  ssh -i $KEY.pem ubuntu@$IP
  - M4Avatar: follow https://github.com/DivineFlame/M4Avatar/blob/main/deploy/dokploy/README.md
      (settings:  bash make-env.sh $SSLIP <your email> $IP)
EOF
else
  cat <<EOF

The server is up ($IP) but Dokploy did not answer within $WAIT_MINUTES minutes.
Check the install log:
  ssh -i $KEY.pem ubuntu@$IP 'sudo tail -60 /var/log/cloud-init-output.log'
Running this script again just waits again; it does not make a second server.
EOF
  exit 2
fi
