#!/usr/bin/env bash
set -euo pipefail

PROFILE="ec2x"


# AWS CLI profile name -> account ID / region / security group ID / IAM instance profile name.
# Replace the <...> placeholders before running.
declare -A PROFILE_ACCOUNT_ID=(
    ["ec2c"]="350104937619"
    ["ec2x"]="410330524497"
)
declare -A PROFILE_REGION=(
    ["ec2c"]="us-west-2"
    ["ec2x"]="us-east-2"
)
declare -A PROFILE_SECURITY_GROUP=(
    ["ec2c"]="sg-02c25290b4a7ac0cc"
    ["ec2x"]="sg-03bca466c46be495e"
)
declare -A PROFILE_IAM_PROFILE=(
    ["ec2c"]="EC2-Role-S3+ECR"
    ["ec2x"]="EC2-Role-ECR"
)

# Select the profile: first argument, else $PROFILE, else ec2x.
PROFILE="${1:-${PROFILE:-ec2x}}"
if [[ -z "${PROFILE_ACCOUNT_ID[$PROFILE]:-}" ]]; then
    echo "Unknown profile '$PROFILE'. Valid: ${!PROFILE_ACCOUNT_ID[*]}" >&2
    exit 1
fi
ACCOUNT_ID="${PROFILE_ACCOUNT_ID[$PROFILE]}"
REGION="${PROFILE_REGION[$PROFILE]}"
SECURITY_GROUP="${PROFILE_SECURITY_GROUP[$PROFILE]}"
IAM_PROFILE="${PROFILE_IAM_PROFILE[$PROFILE]}"
for v in "$ACCOUNT_ID" "$REGION" "$SECURITY_GROUP" "$IAM_PROFILE"; do
    if [[ "$v" == *"<"* ]]; then
        echo "Profile '$PROFILE' still has placeholder values in ec2-cpu.sh: $v" >&2
        exit 1
    fi
done
IAM_PROFILE_ARN="arn:aws:iam::${ACCOUNT_ID}:instance-profile/${IAM_PROFILE}"

# user-data script name -> AMI ID
declare -A AMI_MAP=(
    # ["cpu-gnome-26.sh"]="ami-0b31b62e84f68cacd"
    ["cpu-gnome-24.sh"]="ami-05ae021d2a6f8d5a2"
    # ["cpu-icewm-24.sh"]="ami-05ae021d2a6f8d5a2"
)

# user-data script name -> instance ID
declare -A INSTANCE_IDS=()

for USERDATA in "${!AMI_MAP[@]}"; do
    AMI_ID="${AMI_MAP[$USERDATA]}"
    if [[ ! -f "$USERDATA" ]]; then
        echo "Skipping $USERDATA: file not found" >&2
        continue
    fi
    NAME="${USERDATA%.sh}"
    INSTANCE_IDS[$USERDATA]=$(aws ec2 run-instances --profile "$PROFILE" --region "$REGION" --image-id "$AMI_ID" --instance-type 'c8i.xlarge' --key-name 'ec2_sage' --block-device-mappings '{"DeviceName":"/dev/sda1","Ebs":{"Encrypted":false,"DeleteOnTermination":true,"Iops":3000,"VolumeSize":15,"VolumeType":"gp3","Throughput":125}}' --security-group-ids "$SECURITY_GROUP" --iam-instance-profile "Arn=${IAM_PROFILE_ARN}" --metadata-options '{"HttpEndpoint":"enabled","HttpPutResponseHopLimit":2,"HttpTokens":"required"}' --count '1' --user-data "file://${USERDATA}" --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=${NAME}}]" --query 'Instances[0].InstanceId' --output text)
    echo "$USERDATA ($AMI_ID) launched: ${INSTANCE_IDS[$USERDATA]}"
done

for USERDATA in "${!INSTANCE_IDS[@]}"; do
    INSTANCE_ID="${INSTANCE_IDS[$USERDATA]}"
    aws ec2 wait instance-running --instance-ids "$INSTANCE_ID" --profile "$PROFILE" --region "$REGION"
    PUBLIC_IP=$(aws ec2 describe-instances \
      --instance-ids "$INSTANCE_ID" \
      --query 'Reservations[0].Instances[0].PublicIpAddress' \
      --profile "$PROFILE" \
      --region "$REGION" \
      --output text)
    echo "$USERDATA ($INSTANCE_ID) Public IP: $PUBLIC_IP"
done
