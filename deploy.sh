#!/usr/bin/env bash
set -euo pipefail

CONFIG_FILE="./deploy.conf"
DESTROY=0
REUPLOAD=0
DRY_RUN=0

usage() {
    cat <<EOF
Usage: $0 [--destroy | --reupload] [--dry-run] [-c CONFIG_FILE]

  (no flags)   Upload image if not already present, then deploy an instance.
               If the instance already exists, prompt to delete it first.
  --destroy    Delete the instance and its boot volume. Image is preserved.
  --reupload   Force re-upload of the image. Does NOT deploy an instance.
  --dry-run    Print the openstack commands that would be run, but do not
               execute any state-changing call. Existence checks still run.
  -c FILE      Path to config file (default: ./deploy.conf).

Config file (shell-sourced) must define:
  source_image_path   Path to local qcow2 file. Image name = basename without extension.
  security_groups     Comma-separated list of existing security groups.
  flavor              Flavor name or ID.
  instance_name       Name for the server.
  instance_network    Network name or ID.
  availability_zone   AZ name.
  volume_size         Boot volume size in GB.
  image_properties    (optional) Bash array of KEY=VALUE properties applied at image upload,
                      e.g. (hw_disk_bus=scsi hw_firmware_type=uefi).
EOF
    exit 1
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --destroy)  DESTROY=1; shift ;;
        --reupload) REUPLOAD=1; shift ;;
        --dry-run)  DRY_RUN=1; shift ;;
        -c)         CONFIG_FILE="${2:?-c requires a path}"; shift 2 ;;
        -h|--help)  usage ;;
        *)          echo "Unknown option: $1" >&2; usage ;;
    esac
done

if (( DESTROY && REUPLOAD )); then
    echo "Error: --destroy and --reupload are mutually exclusive." >&2
    exit 1
fi

if [[ ! -f "$CONFIG_FILE" ]]; then
    echo "Error: config file not found: $CONFIG_FILE" >&2
    exit 1
fi

# shellcheck disable=SC1090
source "$CONFIG_FILE"

: "${source_image_path:?source_image_path not set in $CONFIG_FILE}"
: "${security_groups:?security_groups not set in $CONFIG_FILE}"
: "${flavor:?flavor not set in $CONFIG_FILE}"
: "${instance_name:?instance_name not set in $CONFIG_FILE}"
: "${instance_network:?instance_network not set in $CONFIG_FILE}"
: "${availability_zone:?availability_zone not set in $CONFIG_FILE}"
: "${volume_size:?volume_size not set in $CONFIG_FILE}"

command -v openstack >/dev/null 2>&1 || { echo "Error: openstack CLI not found in PATH." >&2; exit 1; }

image_basename="$(basename "$source_image_path")"
image_name="${image_basename%.*}"

run() {
    if (( DRY_RUN )); then
        printf '[dry-run] '
        printf '%q ' "$@"
        printf '\n'
    else
        "$@"
    fi
}

if (( DRY_RUN )); then
    echo "*** DRY RUN: no state-changing openstack calls will be executed. ***"
fi

image_exists() {
    openstack image show "$image_name" >/dev/null 2>&1
}

instance_exists() {
    openstack server show "$instance_name" >/dev/null 2>&1
}

upload_image() {
    if [[ ! -f "$source_image_path" ]]; then
        echo "Error: source image file not found: $source_image_path" >&2
        exit 1
    fi
    local -a prop_args=()
    local p
    for p in "${image_properties[@]:-}"; do
        [[ -n "$p" ]] && prop_args+=(--property "$p")
    done
    echo ">> Uploading image '$image_name' from '$source_image_path'${prop_args:+ with ${#prop_args[@]} property flag(s)}..."
    run openstack image create \
        --disk-format qcow2 \
        --container-format bare \
        --file "$source_image_path" \
        "${prop_args[@]}" \
        "$image_name"
}

delete_image() {
    echo ">> Deleting existing image '$image_name'..."
    run openstack image delete "$image_name"
}

get_attached_volume_ids() {
    openstack server show "$instance_name" -f json -c volumes_attached 2>/dev/null \
        | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
    vols = data.get("volumes_attached") or []
    for v in vols:
        if isinstance(v, dict) and v.get("id"):
            print(v["id"])
except Exception:
    pass
'
}

destroy_instance() {
    if ! instance_exists; then
        echo "Instance '$instance_name' does not exist; nothing to destroy."
        return 0
    fi
    local vol_ids
    vol_ids="$(get_attached_volume_ids)"

    echo ">> Deleting instance '$instance_name'..."
    run openstack server delete --wait "$instance_name"

    if [[ -n "$vol_ids" ]]; then
        while IFS= read -r vid; do
            [[ -z "$vid" ]] && continue
            echo ">> Deleting volume $vid..."
            run openstack volume delete "$vid" || echo "   (warning: failed to delete volume $vid; it may already be gone)"
        done <<< "$vol_ids"
    fi
}

deploy_instance() {
    echo ">> Deploying instance '$instance_name'..."
    local -a sg_args=()
    local sg
    IFS=',' read -ra _sgs <<< "$security_groups"
    for sg in "${_sgs[@]}"; do
        sg="${sg#"${sg%%[![:space:]]*}"}"
        sg="${sg%"${sg##*[![:space:]]}"}"
        [[ -n "$sg" ]] && sg_args+=(--security-group "$sg")
    done

    run openstack server create \
        --flavor "$flavor" \
        --image "$image_name" \
        --network "$instance_network" \
        --availability-zone "$availability_zone" \
        --boot-from-volume "$volume_size" \
        "${sg_args[@]}" \
        --wait \
        "$instance_name"
}

if (( DESTROY )); then
    destroy_instance
    exit 0
fi

if (( REUPLOAD )); then
    if image_exists; then
        delete_image
    fi
    upload_image
    exit 0
fi

# No flags: full deploy flow.
if instance_exists; then
    if (( DRY_RUN )); then
        echo "Instance '$instance_name' already exists. (dry-run: would prompt to delete, assuming yes)"
        destroy_instance
    else
        read -r -p "Instance '$instance_name' already exists. Delete it and continue? [y/N] " ans
        case "$ans" in
            y|Y|yes|YES) destroy_instance ;;
            *) echo "Aborting."; exit 1 ;;
        esac
    fi
fi

if image_exists; then
    echo "Image '$image_name' already present; skipping upload."
else
    upload_image
fi

deploy_instance
echo ">> Done."
