#!/usr/bin/env bash
# Make the server launch-ec2.sh created bigger, keeping its data, IP and everything on it.
#
#   TYPE=m7i.xlarge bash resize-ec2.sh          # more CPU / RAM (restarts the server, about 2 minutes)
#   DISK=80 bash resize-ec2.sh                  # more disk (no data lost; the restart makes it usable)
#   TYPE=m7i.xlarge DISK=80 bash resize-ec2.sh  # both at once, one restart
#
# A disk can only grow, and AWS allows one disk change about every 6 hours.
# Common sizes (Intel):  m7i.large 2 vCPU/8 GB   m7i.xlarge 4/16   m7i.2xlarge 8/32   c7i.xlarge 4/8
set -euo pipefail

REGION="${REGION:-${AWS_REGION:-ap-south-1}}"
NAME="${NAME:-dokploy}"
TYPE="${TYPE:-}"; DISK="${DISK:-}"
export AWS_REGION="$REGION" AWS_DEFAULT_REGION="$REGION"
die() { printf '\nERROR: %s\n' "$*" >&2; exit 1; }
[[ -n "$TYPE$DISK" ]] || die "Say what to change, e.g.  TYPE=m7i.xlarge bash resize-ec2.sh  or  DISK=80 bash resize-ec2.sh"

ID=$(aws ec2 describe-instances \
  --filters "Name=tag:Name,Values=$NAME" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
  --query 'Reservations[0].Instances[0].InstanceId' --output text)
[[ "$ID" == i-* ]] || die "No server named '$NAME' in $REGION."
NOW=$(aws ec2 describe-instances --instance-ids "$ID" --query 'Reservations[0].Instances[0].InstanceType' --output text)
VOL=$(aws ec2 describe-instances --instance-ids "$ID" \
  --query 'Reservations[0].Instances[0].BlockDeviceMappings[0].Ebs.VolumeId' --output text)
SIZE=$(aws ec2 describe-volumes --volume-ids "$VOL" --query 'Volumes[0].Size' --output text)
echo "Server $NAME ($ID): now $NOW with a ${SIZE} GB disk"

if [[ -n "$TYPE" && "$TYPE" != "$NOW" ]]; then
  OFFERED=$(aws ec2 describe-instance-type-offerings --location-type region \
    --filters "Name=instance-type,Values=$TYPE" --query 'InstanceTypeOfferings[0].InstanceType' --output text)
  [[ "$OFFERED" == "$TYPE" ]] || die "$TYPE is not offered in $REGION."
  a_now=$(aws ec2 describe-instance-types --instance-types "$NOW" --query 'InstanceTypes[0].ProcessorInfo.SupportedArchitectures' --output text)
  a_new=$(aws ec2 describe-instance-types --instance-types "$TYPE" --query 'InstanceTypes[0].ProcessorInfo.SupportedArchitectures' --output text)
  [[ "$a_now" == *x86_64* && "$a_new" == *x86_64* || "$a_now" == *arm64* && "$a_new" == *arm64* ]] \
    || die "$TYPE uses a different CPU type ($a_new) from $NOW ($a_now), so it cannot run this server's disk. Pick an Intel/AMD size."
else
  TYPE=""
fi
if [[ -n "$DISK" ]]; then
  (( DISK > SIZE )) || { (( DISK == SIZE )) && DISK="" || die "A disk can only grow: it is ${SIZE} GB now."; }
fi
[[ -n "$TYPE$DISK" ]] || { echo "Nothing to change."; exit 0; }

echo "Changing:${TYPE:+ server $NOW -> $TYPE}${DISK:+ disk ${SIZE} -> ${DISK} GB}"
[[ -z "$TYPE" ]] || echo "The server restarts: calls and sites on it stop for about 2 minutes."
if [[ "${YES:-}" != 1 ]]; then
  read -r -p "Continue? [y/N] " answer; [[ "$answer" == [yY]* ]] || { echo "Cancelled."; exit 1; }
fi

if [[ -n "$DISK" ]]; then
  aws ec2 modify-volume --volume-id "$VOL" --size "$DISK" >/dev/null
  echo "Disk growing to ${DISK} GB (works while the server runs)"
  for i in $(seq 60); do
    st=$(aws ec2 describe-volumes-modifications --volume-ids "$VOL" \
      --query 'VolumesModifications[0].ModificationState' --output text)
    [[ "$st" == optimizing || "$st" == completed ]] && break
    [[ "$st" == failed ]] && die "AWS could not grow the disk."
    sleep 5
  done
fi
if [[ -n "$TYPE" ]]; then
  aws ec2 stop-instances --instance-ids "$ID" >/dev/null
  echo "Stopping $ID ..."; aws ec2 wait instance-stopped --instance-ids "$ID"
  aws ec2 modify-instance-attribute --instance-id "$ID" --instance-type "{\"Value\":\"$TYPE\"}"
  aws ec2 start-instances --instance-ids "$ID" >/dev/null
  echo "Starting as $TYPE ..."; aws ec2 wait instance-running --instance-ids "$ID"
elif [[ -n "$DISK" ]]; then
  # Ubuntu enlarges its partition and file system at every start, so a reboot puts the new space to use
  aws ec2 reboot-instances --instance-ids "$ID"
  echo "Restarting so the new space is used ..."; sleep 30; aws ec2 wait instance-running --instance-ids "$ID"
fi
IP=$(aws ec2 describe-instances --instance-ids "$ID" --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)
echo "Done. Same address: $IP. Check with:  ssh -i $NAME-key.pem ubuntu@$IP 'nproc; free -g; df -h /'"
