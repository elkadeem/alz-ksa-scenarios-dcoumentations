variable "agent_image_source_registry_uri" {
  description = "Host name of the public registry the agent image is imported from (no scheme or path). Anonymous pull only; no credentials are supported."
  type        = string
  default     = "ghcr.io"
  nullable    = false

  validation {
    condition     = !var.use_self_hosted_agents || can(regex("^[a-z0-9]+([.-][a-z0-9]+)*(:[0-9]{1,5})?$", var.agent_image_source_registry_uri))
    error_message = "agent_image_source_registry_uri must be a registry host name such as ghcr.io, without https:// or a path."
  }
}

variable "agent_image_source_image" {
  description = "Source repository:tag or repository@sha256:digest, without a registry hostname. Defaults to the published agent image based on upstream commit 57a937f with LF normalization, pinned by index digest."
  type        = string
  default     = "elkadeem/azdo-agent-aci@sha256:06f0689127f9e02fcc64ec9df1d7a7399fc441934abca1cd1a07d41eb7fe751b"
  nullable    = false

  validation {
    condition     = !var.use_self_hosted_agents || can(regex("^[a-z0-9]+([._/-][a-z0-9]+)*(:[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}|@sha256:[a-f0-9]{64})$", var.agent_image_source_image))
    error_message = "agent_image_source_image must be repository:tag or repository@sha256:<64 lowercase hex characters>, without the registry hostname."
  }
}
