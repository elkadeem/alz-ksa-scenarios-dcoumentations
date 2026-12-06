variable "runner_image_source_registry_uri" {
  description = "Host name of the public registry the runner image is imported from (no scheme or path). Anonymous pull only; no credentials are supported."
  type        = string
  default     = "ghcr.io"
  nullable    = false

  validation {
    condition     = !var.use_self_hosted_runners || can(regex("^[a-z0-9]+([.-][a-z0-9]+)*(:[0-9]{1,5})?$", var.runner_image_source_registry_uri))
    error_message = "runner_image_source_registry_uri must be a registry host name such as ghcr.io, without https:// or a path."
  }
}

variable "runner_image_source_image" {
  description = "Source repository:tag or repository@sha256:digest, without a registry hostname. Defaults to the published upstream GitHub runner image (commit 57a937f). Pin by digest once published."
  type        = string
  default     = "elkadeem/github-runner-aci:57a937f"
  nullable    = false

  validation {
    condition     = !var.use_self_hosted_runners || (can(regex("^[a-z0-9]+([._/-][a-z0-9]+)*(:[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}|@sha256:[a-f0-9]{64})$", var.runner_image_source_image)) && !can(regex("^[^/]*[.:][^/]*/|^localhost/", var.runner_image_source_image)))
    error_message = "runner_image_source_image must be repository:tag or repository@sha256:<64 lowercase hex characters>, without the registry hostname."
  }
}
