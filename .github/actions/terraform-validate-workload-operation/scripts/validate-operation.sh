#!/usr/bin/env bash
set -euo pipefail

case "${EXECUTE_DESTROY}" in
  true | false) ;;
  *)
    echo "::error::execute-destroy must be true or false." >&2
    exit 1
    ;;
esac

case "${OPERATION}" in
  apply) ;;
  destroy-environments)
    if [[ -n ${SHARED_ROOT} ]]; then
      echo "::error::Environment destruction must not include a shared root." >&2
      exit 1
    fi
    ;;
  destroy-shared)
    if [[ -z ${SHARED_ROOT} || ${WORKLOAD_ENVIRONMENT} != "all" || ${DESTROY_SHARED} != "true" ]]; then
      echo "::error::Shared destruction requires a shared root, workload-environment=all and destroy-shared-resources=true." >&2
      exit 1
    fi
    ;;
  *)
    echo "::error::Unsupported Terraform operation." >&2
    exit 1
    ;;
esac
if [[ ${OPERATION} != "apply" && -n ${REPLACE_RESOURCE} ]]; then
  echo "::error::Resource replacement cannot be combined with destruction." >&2
  exit 1
fi
if [[ -n ${REPLACE_RESOURCE} && ${WORKLOAD_ENVIRONMENT} == "all" ]]; then
  echo "::error::replace-resource requires a specific workload-environment, not all." >&2
  exit 1
fi
if [[ ! ${WORKLOAD_ENVIRONMENT} =~ ^[A-Za-z0-9][A-Za-z0-9_-]*$ ]]; then
  echo "::error::Select all or a declared workload environment." >&2
  exit 1
fi
if [[ ${OPERATION} != "apply" ]]; then
  if [[ ! ${WORKLOAD} =~ ^[A-Za-z0-9][A-Za-z0-9_-]*$ || ${WORKLOAD} == "example" ]]; then
    echo "::error::Supply one workload manifest name without a path or extension." >&2
    exit 1
  fi
  if [[ ${PLATFORM_ENVIRONMENT} != "dev" && ${PLATFORM_ENVIRONMENT} != "prd" ]]; then
    echo "::error::The platform environment must be dev or prd." >&2
    exit 1
  fi
  if [[ -z ${MANIFEST_DIRECTORY} || ${MANIFEST_DIRECTORY} == /* || "/${MANIFEST_DIRECTORY}/" == *"/../"* ]]; then
    echo "::error::manifest-directory must be a non-empty repository-relative path without parent traversal." >&2
    exit 1
  fi
  manifest="${MANIFEST_DIRECTORY}/${PLATFORM_ENVIRONMENT}/${WORKLOAD}.yaml"
  if [[ ! -f ${manifest} ]]; then
    echo "::error::The selected workload manifest does not exist." >&2
    exit 1
  fi
  if [[ $(realpath -m "${WORKING_DIR}/${INPUT_FILE_PATTERN}") != "$(realpath -m "${manifest}")" ]]; then
    echo "::error::Destroy input must select exactly the selected workload manifest, without wildcards." >&2
    exit 1
  fi
  if [[ ${EXECUTE_DESTROY} == "true" && ${CONFIRM_WORKLOAD} != "${WORKLOAD}" ]]; then
    echo "::error::Repeat the workload name exactly to confirm destruction when execute-destroy is true." >&2
    exit 1
  fi
  if [[ ${DESTROY_SHARED} == "true" && ${WORKLOAD_ENVIRONMENT} != "all" ]]; then
    echo "::error::Shared resources can only be destroyed when all workload environments are selected." >&2
    exit 1
  fi
fi
