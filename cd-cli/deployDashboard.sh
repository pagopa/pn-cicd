#!/usr/bin/env bash
    
set -Eeuo pipefail
trap cleanup SIGINT SIGTERM ERR EXIT

cleanup() {
  trap - SIGINT SIGTERM ERR EXIT
  # script cleanup here
}

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" &>/dev/null && pwd -P)


usage() {
      cat <<EOF
    Usage: $(basename "${BASH_SOURCE[0]}") [-h] [-v] [-p <aws-profile>] -r <aws-region> -e <env-type> -i <github-commitid> [-c <custom_config_dir>] -b <artifactBucketName>

    [-h]                      : this help message
    [-v]                      : verbose mode
    [-p <aws-profile>]        : aws cli profile (optional)
    -r <aws-region>           : aws region as eu-south-1
    -e <env-type>             : one of dev / uat / svil / coll / cert / prod
    -i <github-commitid>      : commitId for github repository pagopa/pn-infra
    [-c <custom_config_dir>]  : where tor read additional env-type configurations
    -b <artifactBucketName>   : bucket name to use as temporary artifacts storage
    
EOF
  exit 1
}

parse_params() {
  # default values of variables set from params
  project_name=pn
  work_dir=$HOME/tmp/deploy
  custom_config_dir=""
  aws_profile=""
  aws_region=""
  env_type=""
  pn_infra_commitid=""
  bucketName=""
  LambdasBucketName=""

  while :; do
    case "${1-}" in
    -h | --help) usage ;;
    -v | --verbose) set -x ;;
    -p | --profile) 
      aws_profile="${2-}"
      shift
      ;;
    -r | --region) 
      aws_region="${2-}"
      shift
      ;;
    -e | --env-name) 
      env_type="${2-}"
      shift
      ;;
    -i | --infra-commitid) 
      pn_infra_commitid="${2-}"
      shift
      ;;
    -c | --custom-config-dir) 
      custom_config_dir="${2-}"
      shift
      ;;
    -w | --work-dir) 
      work_dir="${2-}"
      shift
      ;;
    -b | --bucket-name) 
      bucketName="${2-}"
      shift
      ;;
    -B | --lambda-bucket-name) 
      LambdasBucketName="${2-}"
      shift
      ;;
    -?*) die "Unknown option: $1" ;;
    *) break ;;
    esac
    shift
  done

  args=("$@")

  # check required params and arguments
  [[ -z "${env_type-}" ]] && usage 
  [[ -z "${pn_infra_commitid-}" ]] && usage
  [[ -z "${bucketName-}" ]] && usage
  [[ -z "${aws_region-}" ]] && usage
  [[ -z "${LambdasBucketName-}" ]] && usage
  return 0
}

dump_params(){
  echo ""
  echo "######      PARAMETERS      ######"
  echo "##################################"
  echo "Project Name:       ${project_name}"
  echo "Work directory:     ${work_dir}"
  echo "Custom config dir:  ${custom_config_dir}"
  echo "Infra CommitId:     ${pn_infra_commitid}"
  echo "Env Name:           ${env_type}"
  echo "AWS region:         ${aws_region}"
  echo "AWS profile:        ${aws_profile}"
  echo "Bucket Name:        ${bucketName}"
  echo "Lambda Bucket Name: ${LambdasBucketName}"
}

# START SCRIPT

parse_params "$@"
dump_params

cwdir=$(pwd)
cd $work_dir


echo "=== Download pn-infra" 
if ( [ ! -e pn-infra ] ) then 
  git clone https://github.com/pagopa/pn-infra.git
fi

echo ""
echo "=== Checkout pn-infra commitId=${pn_infra_commitid}"
( cd pn-infra && git fetch && git checkout $pn_infra_commitid )
echo " - copy custom config"
if ( [ ! -z "${custom_config_dir}" ] ) then
  cp -r $custom_config_dir/pn-infra .
fi

echo ""
echo "=== Base AWS command parameters"
aws_command_base_args=""
if ( [ ! -z "${aws_profile}" ] ) then
  aws_command_base_args="${aws_command_base_args} --profile $aws_profile"
fi
if ( [ ! -z "${aws_region}" ] ) then
  aws_command_base_args="${aws_command_base_args} --region  $aws_region"
fi
echo ${aws_command_base_args}

account_id=$(aws ${aws_command_base_args} sts get-caller-identity --query "Account" --output text)
echo " - Account Id: ${account_id}"


templateBucketS3BaseUrl="s3://${bucketName}/pn-infra/${pn_infra_commitid}"
templateBucketHttpsBaseUrl="https://s3.${aws_region}.amazonaws.com/${bucketName}/pn-infra/${pn_infra_commitid}/runtime-infra"
echo " - Bucket Name: ${bucketName}"
echo " - Bucket Template S3 Url: ${templateBucketS3BaseUrl}"
echo " - Bucket Template HTTPS Url: ${templateBucketHttpsBaseUrl}"


echo ""
echo "=== Upload files to bucket"
aws ${aws_command_base_args} \
    s3 cp pn-infra $templateBucketS3BaseUrl \
      --recursive --exclude ".git/*"

echo "Load all outputs in a single file for next stack deployments"
INFRA_ALL_OUTPUTS_FILE=infra_all_outputs-${env_type}.json
(cd ${cwdir}/commons && ./merge-infra-outputs-core.sh -r ${aws_region} -e ${env_type} -o ${work_dir}/${INFRA_ALL_OUTPUTS_FILE} )

echo "## start merge all ##"
cat $INFRA_ALL_OUTPUTS_FILE
echo "## end merge all ##"

echo ""
echo "Upload dashboard template bucket S3"

dashboardTemplateBucketName=pn-datamonitoring-${aws_region}-${account_id}
dashboardTemplateS3Url=s3://${dashboardTemplateBucketName}
echo " - Dashboard Bucket Template S3 Url: ${dashboardTemplateS3Url}"

if ( [ -d pn-infra/runtime-infra/dashboard ] ) then
  aws ${aws_command_base_args} \
      s3 cp pn-infra/runtime-infra/dashboard ${dashboardTemplateS3Url}/dashboard \
      --recursive --exclude ".git/*" --quiet
else
  echo " - No pn-infra/runtime-infra/dashboard directory found, skipping upload"
fi

## Script to get metric alarms not used by any composite alarm
if ( [ -f pn-infra/runtime-infra/pn-oer-dashboard.yaml ] ) then
    echo "Deploy OER dashboard deploy"
    aws ${aws_command_base_args} cloudwatch describe-alarms | jq -r '.MetricAlarms[].AlarmArn' | tee all_metric_alarms.txt
    aws ${aws_command_base_args} cloudwatch describe-alarms --alarm-types CompositeAlarm | jq -r '.CompositeAlarms[].AlarmRule' | grep -o '(.*)' | sed 's/[()]//g' | sed 's/ OR /\n/g' | sed 's/ALARM//g' | sort -u | tee used.txt

    comm -3 all_metric_alarms.txt used.txt | tee not_referenced_metric_allarms.txt

    applicationLoadBalancerListenerArn=$(cat $INFRA_ALL_OUTPUTS_FILE | jq -r '.ApplicationLoadBalancerListenerArn') 
    echo "ApplicationLoadBalancerListenerArn=${applicationLoadBalancerListenerArn}"
    
    raddTargetGroupArn=$( aws ${aws_command_base_args}  elbv2 describe-rules --listener-arn ${applicationLoadBalancerListenerArn}  \
       --query "Rules[].{Host:Conditions[0].Values[0],TargetGroup:Actions[0].TargetGroupArn}" | jq -r \
       ".[] | select(.Host==\"/radd/*\") | .TargetGroup")
    
    OptionalParameters=""
    
    if ( [ ! -z "$raddTargetGroupArn" ] ) then
      delimiter="listener/"
      s=$applicationLoadBalancerListenerArn$delimiter
      array=();
      while [[ $s ]]; do
          array+=( "${s%%"$delimiter"*}" );
          s=${s#*"$delimiter"};
      done;

      albRef=${array[1]}

      delimiter1="targetgroup/"
      s1=$raddTargetGroupArn$delimiter1
      array1=();
      while [[ $s1 ]]; do
          array1+=( "${s1%%"$delimiter1"*}" );
          s1=${s1#*"$delimiter1"};
      done;

      raddRef="targetgroup/"${array1[1]}
      OptionalParameters="\"Alb=${albRef}\",\"RaddTargetGroup=${raddRef}\",\"TemplateBucketBaseUrl=${templateBucketHttpsBaseUrl}\""
    fi

    echo "Optional Parameters ${OptionalParameters}"
    
    ParamFilePath="pn-infra/runtime-infra/pn-oer-dashboard-${env_type}-cfg.json"
    TmpFilePath=terraform-merge-${env_type}-cfg.json

    if ( [ -f "$INFRA_ALL_OUTPUTS_FILE" ] ) then
      echo "Merging outputs of ${INFRA_ALL_OUTPUTS_FILE} into pn-oer-dashboard"

      echo ""
      echo "= Enanched Terraform parameters file for pn-oer-dashboard"
      jq -s "{ \"Parameters\": .[0] } * .[1]" ${INFRA_ALL_OUTPUTS_FILE} ${ParamFilePath} >  ${TmpFilePath}
      mv ${TmpFilePath} ${ParamFilePath}
    fi

    OptionalParameters="${OptionalParameters}, \"ProjectName=${project_name}\",\"DataMonitoringBucketName=${dashboardTemplateBucketName}\""

    PipelineParams="\"Version=cd_scripts_commitId=${cd_scripts_commitId},pn_infra_commitId=${pn_infra_commitId}\",$OptionalParameters"
    EnanchedParamFilePath="pn-infra/runtime-infra/pn-oer-dashboard-${env_type}-enhanced-cfg.json"

    echo ""
    echo "= Enanched parameters file"
    jq -c "." \
      ${ParamFilePath} \
      | jq -s ".[] | .Parameters" | sed -e 's/": "/=/' -e 's/^{$/[/' -e 's/^}$/,/' \
      > ${EnanchedParamFilePath}
    echo "${PipelineParams} ]" >> ${EnanchedParamFilePath}
    cat ${EnanchedParamFilePath}

    aws ${aws_command_base_args} cloudformation deploy \
        --stack-name pn-oer-dashboard-${env_type} \
        --capabilities CAPABILITY_NAMED_IAM \
        --s3-bucket ${bucketName} \
        --template-file pn-infra/runtime-infra/pn-oer-dashboard.yaml \
        --tags Microservice=pn-infra-monitoring \
        --parameter-overrides file://$( realpath ${EnanchedParamFilePath} )
    
    if ( [ -f pn-infra/runtime-infra/pn-business-dashboard.yaml ] ) then
      aws ${aws_command_base_args} cloudformation deploy \
        --stack-name pn-business-dashboard-${env_type} \
        --capabilities CAPABILITY_NAMED_IAM \
        --s3-bucket ${bucketName} \
        --template-file pn-infra/runtime-infra/pn-business-dashboard.yaml \
        --tags Microservice=pn-infra-monitoring \
        --parameter-overrides file://$( realpath ${EnanchedParamFilePath} )
    else
      echo "Skipped Business dashboard deploy"
    fi
else
    echo "Skipped OER dashboard deploy"
fi

CdcDashboardTemplate="pn-infra/runtime-infra/pn-cdc-consumer-dashboard.yaml"
CdcDashboardConfig="pn-infra/runtime-infra/pn-cdc-consumer-dashboard-${env_type}-cfg.json"
if [ ! -f "$CdcDashboardTemplate" ] || [ ! -f "$CdcDashboardConfig" ]; then
    echo "Skipped CDC consumer dashboard deploy: template or environment config not found"
else
    MonitoredKinesisStreamNames=$(jq -er '
        .Parameters.MonitoredKinesisStreamNames
        | if . == null then "" elif type == "string" then . else error("Expected a comma-separated string") end
    ' "$CdcDashboardConfig") || {
        echo "Invalid MonitoredKinesisStreamNames in ${CdcDashboardConfig}" >&2
        exit 1
    }

    if [[ "$MonitoredKinesisStreamNames" =~ [^[:space:]] ]]; then
        PostDeployRunId="${CODEBUILD_BUILD_ID:-$(date -u +%Y%m%dT%H%M%SZ)-$$}"
        aws ${aws_command_base_args} cloudformation deploy \
            --stack-name "pn-cdc-consumer-dashboard-${env_type}" \
            --capabilities CAPABILITY_AUTO_EXPAND \
            --template-file "$CdcDashboardTemplate" \
            --tags Microservice=pn-infra-monitoring \
            --parameter-overrides "MonitoredKinesisStreamNames=${MonitoredKinesisStreamNames}" \
              "PostDeployRunId=${PostDeployRunId}"
    else
        echo "Skipped CDC consumer dashboard deploy: no monitored Kinesis streams configured"
    fi
fi
