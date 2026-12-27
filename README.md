# Azure Landing Zones for Saudi Arabia East: Terraform scenarios

This repository documents and tracks Terraform [Azure Landing Zones (ALZ) accelerator](https://azure.github.io/Azure-Landing-Zones/accelerator/) scenarios adapted for **Saudi Arabia East**, for both **GitHub** and **Azure DevOps**. It holds the accelerator configuration files, the Saudi-specific customizations, and file-by-file runbooks explaining what was changed and why.

## Recommended starting point

> **If your team does not want to edit and assemble configuration files manually, start with Mohamed Selim's prewired packages.** They already contain the Saudi-specific customizations, a launcher script, and Word instructions explaining what changed and in which files. Download the one you need with **Code → Download ZIP**, fill in the customer inputs, and run the included launcher.
>
> | Platform | Hub-spoke NVA-ready | vWAN NVA-ready |
> | --- | --- | --- |
> | **GitHub** | [saudi-alz-github-hub-spoke-nva](https://github.com/moselim200/saudi-alz-github-hub-spoke-nva) | [saudi-alz-github-vwan-nva](https://github.com/moselim200/saudi-alz-github-vwan-nva) |
> | **Azure DevOps** | [saudi-alz-azuredevops-hub-spoke-nva](https://github.com/moselim200/saudi-alz-azuredevops-hub-spoke-nva) | [saudi-alz-azuredevops-vwan-nva](https://github.com/moselim200/saudi-alz-azuredevops-vwan-nva) |
>
> **Reported status (from the package owner, not independently verified):** both GitHub scenarios worked in the owner's testing; Azure DevOps vWAN testing is underway; Azure DevOps hub-spoke still needs end-to-end verification.

Customer-specific inputs and validation are still required with these packages. Read the [GitHub prerequisites](https://azure.github.io/Azure-Landing-Zones/accelerator/1_prerequisites/github/) or [Azure DevOps prerequisites](https://azure.github.io/Azure-Landing-Zones/accelerator/1_prerequisites/azuredevops/) before starting.

**Please test in a fresh, isolated environment and share your results and any issues**, including sanitized errors and pipeline links, without credentials, state files, or customer-sensitive information.

## What this repository adds

The packages above are fixed, ready-to-run profiles. This repository is the **reference and customization route**, for teams that need to understand, review, or change the configuration:

- **Runbooks** that explain every Saudi-specific change, its reason, and its limits.
- **Tracked source** for the configuration and module overlays, so changes can be reviewed and versioned.
- **Cross-checks** of the NVA runbooks against the packages above. Those packages are treated as **test references, not the source of truth**.
- For scenarios 6 and 9, an **offline staged validation** (`tests\Invoke-StagedValidation.ps1`) that overlays the configuration on the pinned starter and runs `fmt`, `init`, `validate`, and mocked tests without Azure credentials.

## Scenarios

| Scenario | Azure DevOps | GitHub |
| --- | --- | --- |
| **6**: single-region hub and spoke VNet with Azure Firewall | [Runbook](devops/single-region-hub-and-spoke-vnet-with-azure-firewall/README.md) | Not provided |
| **8**: single-region hub and spoke VNet with NVA | [Runbook](devops/single-region-hub-and-spoke-vnet-with-nva/README.md) | [Runbook](github/single-region-hub-and-spoke-vnet-with-nva/README.md) |
| **9**: single-region Virtual WAN with NVA | [Runbook](devops/single-region-virtual-wan-with-nva/README.md) | [Runbook](github/single-region-virtual-wan-with-nva/README.md) |

Each runbook is independent: choose one topology and delivery platform, then follow that README from prerequisites through operations. No other scenario README is required.

```text
devops\<scenario>\    Azure DevOps: README, config (inputs, tfvars, lib, modules), tests
github\<scenario>\    GitHub: README, config (inputs, tfvars, lib, modules), tests
```

Each scenario's `config` folder is passed to the accelerator's `Deploy-Accelerator` command. For scenarios available on both platforms, the tfvars, library, and module overlay are shared; `inputs.yaml` and the pipeline-specific steps differ.

## Design summary

- **Region split:** platform resources target **Saudi Arabia East** and policy-assignment identities use **UAE North**. Bootstrap location and image source vary by runbook; cross-region resources and external image sources require data-residency review.
- **Saudi compatibility fixes:** a patched Private DNS module (the upstream region metadata has no Backup DNS code for Saudi Arabia East, so `sae` is supplied), a matching Corp DNS policy parameter, Bastion zones disabled, and a location-only AzureRM validation setting in the pipelines.
- **Reduced baseline:** central monitoring, automatic Defender enablement and DDoS are off in the tracked source. Azure Firewall and Private DNS Resolver are enabled in scenario 6 and disabled in the NVA scenarios; consult each runbook for related policy and service considerations.
- **Pinned versions:** ALZ module `7.1.5`, starter `v17.7.0`, Terraform `1.14.9`, bootstrap `v7.3.2`.

## Important limits

- These are **reduced, not production-ready baselines**. Scenario 6 configures Azure Firewall; scenarios 8 and 9 are NVA-ready foundations without a deployed appliance or license. Spoke workloads and end-to-end traffic validation are not included.
- The runbooks in this repository have **not been verified by an Azure deployment**. Offline validation uses mocked providers and does not prove regional availability, policy acceptance, quota, or RBAC.
- Service availability in Saudi Arabia East is subscription-specific. Recheck it before every deployment. The VPN gateway setting is not validated by any known deployment.
- Do not commit tokens, state files, plans, or generated output. The `.gitignore` files exclude them, but they cannot detect secrets inside valid source files.
