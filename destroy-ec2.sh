#!/usr/bin/env bash
# Delete everything launch-ec2.sh made for NAME: the server (and its disk), the fixed IP, the firewall and the key pair.
# Everything stored on the server is lost.
#
#   bash destroy-ec2.sh            # asks first
#   YES=1 bash destroy-ec2.sh      # no question
set -euo pipefail

REGION="${REGION:-${AWS_REGION:-ap-south-1}}"
NAME="${NAME:-dokploy}"
export AWS_REGION="$REGION" AWS_DEFAULT_REGION="$REGION"
KEY="$NAME-key"; SGNAME="$NAME-sg"

ID=$(aws ec2 describe-instances \
  --filters "Name=tag:Name,Values=$NAME" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
  --query 'Reservations[].Instances[].InstanceId' --output text)
ALLOC=$(aws ec2 describe-addresses --filters "Name=tag:Name,Values=$NAME" --query 'Addresses[].AllocationId' --output text)
SG=$(aws ec2 describe-security-groups --filters "Name=group-name,Values=$SGNAME" --query 'SecurityGroups[].GroupId' --output text)

echo "In $REGION this deletes:"
echo "  server:      ${ID:-none} (with its disk and all data)"
echo "  fixed IP:    ${ALLOC:-none}"
echo "  firewall:    ${SG:-none}"
echo "  key pair:    $KEY"
if [[ "${YES:-}" != 1 ]]; then
  read -r -p "Type the name '$NAME' to confirm: " answer
  [[ "$answer" == "$NAME" ]] || { echo "Cancelled."; exit 1; }
fi

for a in $ALLOC; do
  assoc=$(aws ec2 describe-addresses --allocation-ids "$a" --query 'Addresses[0].AssociationId' --output text)
  [[ "$assoc" == eipassoc-* ]] && aws ec2 disassociate-address --association-id "$assoc"
  aws ec2 release-address --allocation-id "$a" && echo "released IP $a"
done
if [[ -n "$ID" ]]; then
  aws ec2 terminate-instances --instance-ids $ID >/dev/null
  echo "terminating $ID ..."
  aws ec2 wait instance-terminated --instance-ids $ID
fi
for g in $SG; do aws ec2 delete-security-group --group-id "$g" && echo "deleted firewall $g"; done
aws ec2 delete-key-pair --key-name "$KEY" >/dev/null 2>&1 && echo "deleted key pair $KEY" || true
rm -f "$NAME.env"
echo "Done."
