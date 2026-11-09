# Already-parsed manifest fields (via env, set by action.yml from
# parse-image-metadata's outputs) plus this run's CI-computed build
# metadata -> the Packer variables object for this build.
#
# No manifest parsing happens here — parse-image-metadata is the only place
# that reads the raw manifest JSON. This filter just assembles the flat
# object Packer expects, with two branches (parent_type, windows-only
# winrm_bootstrap_enabled) that are genuinely conditional rather than a
# rename.
#
# Every optional value is passed through orNull and then stripped by the
# final with_entries if still empty/null — never defaulted here. A field
# with a Packer variable default (location, vm_size, replication_locations,
# networking_mode, storage_account_type, winrm_bootstrap_enabled,
# ansible_vars_file, installer_*, marketplace_version, plan_*, source_gallery_*) is left
# out entirely when unset, so that variable's `default = ...` block in
# packer/<os_family>/variables.*.pkr.hcl is what actually applies — this
# filter never opines on what "unset" should mean.

def orNull: if . == "" then null else . end;

{
  parent_type: env.PARENT_TYPE,
  manifest_image_id: env.IMAGE_ID,
  image_build_version: env.IMAGE_BUILD_VERSION,
  built_from_parent_version: env.PARENT_VERSION,
  built_from_content_hash: env.CONTENT_HASH,
  subscription_id: env.SUBSCRIPTION_ID,
  target_gallery_subscription_id: env.GALLERY_SUBSCRIPTION_ID,
  target_gallery_resource_group: env.GALLERY_RESOURCE_GROUP,
  target_gallery_name: env.GALLERY_NAME,
  target_gallery_image_definition: env.TARGET_GALLERY_IMAGE_DEFINITION,
  replication_locations: $replication_locations,
  ansible_roles: $ansible_roles,
  ansible_vars_file: (env.ANSIBLE_VARS_FILE | orNull),
  installer_storage_account: (env.INSTALLER_STORAGE_ACCOUNT | orNull),
  installer_container: (env.INSTALLER_CONTAINER | orNull),
  tags: $tags,
  location: (env.REGION | orNull),
  vm_size: (env.VM_SIZE | orNull),
  networking_mode: (env.NETWORKING_MODE | orNull),
  virtual_network_name: (env.PRIVATE_NETWORK_NAME | orNull),
  subnet_name: (env.PRIVATE_SUBNET_NAME | orNull),
  virtual_network_resource_group_name: (env.PRIVATE_NETWORK_RESOURCE_GROUP_NAME | orNull),
  storage_account_type: (env.STORAGE_ACCOUNT_TYPE | orNull),
  plan_name: (env.PLAN_NAME | orNull),
  plan_product: (env.PLAN_PRODUCT | orNull),
  plan_publisher: (env.PLAN_PUBLISHER | orNull),
}
+ (
    if env.PARENT_TYPE == "marketplace" then {
      marketplace_publisher: env.PARENT_PUBLISHER,
      marketplace_offer: env.PARENT_OFFER,
      marketplace_sku: env.PARENT_SKU,
      marketplace_version: (env.PARENT_MARKETPLACE_VERSION | orNull),
    } else {
      source_gallery_image_definition: env.PARENT_GALLERY_IMAGE_DEFINITION,
      source_gallery_resource_group: env.GALLERY_RESOURCE_GROUP,
      source_gallery_name: env.GALLERY_NAME,
      source_gallery_subscription_id: (env.GALLERY_SUBSCRIPTION_ID | orNull),
      source_gallery_image_version: (env.PARENT_GALLERY_VERSION | orNull),
    } end
  )
+ (
    if env.OS_FAMILY == "windows" and env.WINRM_BOOTSTRAP != "" then
      {winrm_bootstrap_enabled: (env.WINRM_BOOTSTRAP == "true")}
    else
      {}
    end
  )
| with_entries(select(.value != null))
