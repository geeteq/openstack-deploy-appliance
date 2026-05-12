# deploy-oneview

A small wrapper around the `openstack` CLI to upload a qcow2 image and deploy a single instance booted from a volume, driven by a config file.

## Requirements

- `openstack` CLI installed and on `PATH`
- `python3` (used to parse `openstack server show` JSON when destroying)
- A sourced OpenStack RC file (or equivalent `OS_*` env vars) before running the script

## Files

- `deploy.sh` — the deploy/destroy script
- `deploy.conf` — sample configuration (edit values to match your cloud)

## Configuration

`deploy.sh` sources `./deploy.conf` by default. Override with `-c <path>`. Required keys:

| Key | Description |
| --- | --- |
| `source_image_path` | Local path to the qcow2 file. Glance image name is the basename without extension (e.g. `ubuntu-22.04.qcow2` → `ubuntu-22.04`). |
| `security_groups`   | Comma-separated list of **existing** security groups. The script does not create any. |
| `flavor`            | Flavor name or ID. |
| `instance_name`     | Server name. |
| `instance_network`  | Network name or ID. |
| `availability_zone` | AZ name. |
| `volume_size`       | Boot volume size in GB. The instance is created with `--boot-from-volume`. |
| `image_properties`  | _(optional)_ Bash array of `KEY=VALUE` properties applied at image upload, e.g. `(hw_disk_bus=scsi hw_firmware_type=uefi)`. Each entry becomes a `--property` flag on `openstack image create`. |

## Usage

```sh
# Source your OpenStack credentials first
source ~/openrc.sh

# Deploy: upload image if missing, then create the instance.
# If the instance already exists, you'll be prompted to delete it first.
./deploy.sh

# Use an alternate config file
./deploy.sh -c prod.conf

# Destroy the instance and its attached boot volume(s). Image is preserved.
./deploy.sh --destroy

# Force re-upload of the image (deletes the existing Glance image first).
# Does NOT deploy an instance.
./deploy.sh --reupload

# Preview the openstack commands that would run, without changing any state.
# Combinable with --destroy or --reupload.
./deploy.sh --dry-run
./deploy.sh --destroy --dry-run
```

## Flag behavior

| Flag | Image | Instance |
| --- | --- | --- |
| _(none)_  | Uploaded only if not already present | Created (prompts to delete if it already exists) |
| `--destroy`  | Untouched | Deleted along with attached volumes |
| `--reupload` | Deleted and re-uploaded | Not created |

`--destroy` and `--reupload` are mutually exclusive.

## Notes

- The script never creates security groups, networks, keypairs, or any other infrastructure — those must already exist in the project.
- When destroying, the script queries `volumes_attached` on the server before deletion, then deletes those volume IDs after the server is gone. Volumes not attached to the server are not touched.
- If the upload is interrupted, the partial Glance image may remain. Use `--reupload` to clear it and try again.
