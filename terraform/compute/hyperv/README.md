---
title: compute/hyperv
description: Talos VMs on Hyper-V (Windows host).
---

# compute/hyperv

VM substrate for Talos clusters on Windows hosts. Provisions Talos
control-plane and worker VMs on the Hyper-V hypervisor (ships with
Windows Pro / Enterprise / Server) — full-VM isolation, not containers.
Pairs with the `cluster/talos` module.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.12.2 |
| <a name="requirement_hyperv"></a> [hyperv](#requirement\_hyperv) | 0.6.0 |
| <a name="requirement_talos"></a> [talos](#requirement\_talos) | 0.11.0 |
| <a name="requirement_time"></a> [time](#requirement\_time) | 0.14.2 |

## Providers

| Name | Version |
|------|---------|
| <a name="provider_hyperv"></a> [hyperv](#provider\_hyperv) | 0.6.0 |
| <a name="provider_talos"></a> [talos](#provider\_talos) | 0.11.0 |
| <a name="provider_time"></a> [time](#provider\_time) | 0.14.2 |

## Modules

No modules.

## Resources

| Name | Type |
|------|------|
| [hyperv_image_file.cidata](https://registry.terraform.io/providers/windsorcli/hyperv/0.6.0/docs/resources/image_file) | resource |
| [hyperv_image_file.images](https://registry.terraform.io/providers/windsorcli/hyperv/0.6.0/docs/resources/image_file) | resource |
| [hyperv_nat_static_mapping.tcp](https://registry.terraform.io/providers/windsorcli/hyperv/0.6.0/docs/resources/nat_static_mapping) | resource |
| [hyperv_nat_static_mapping.udp](https://registry.terraform.io/providers/windsorcli/hyperv/0.6.0/docs/resources/nat_static_mapping) | resource |
| [hyperv_vhd.instance_root](https://registry.terraform.io/providers/windsorcli/hyperv/0.6.0/docs/resources/vhd) | resource |
| [hyperv_virtual_switch.main](https://registry.terraform.io/providers/windsorcli/hyperv/0.6.0/docs/resources/virtual_switch) | resource |
| [hyperv_vm.instances](https://registry.terraform.io/providers/windsorcli/hyperv/0.6.0/docs/resources/vm) | resource |
| [talos_machine_secrets.this](https://registry.terraform.io/providers/siderolabs/talos/0.11.0/docs/resources/machine_secrets) | resource |
| [time_sleep.guest_ipv4](https://registry.terraform.io/providers/hashicorp/time/0.14.2/docs/resources/sleep) | resource |
| [hyperv_iso_volume.cidata](https://registry.terraform.io/providers/windsorcli/hyperv/0.6.0/docs/data-sources/iso_volume) | data source |
| [hyperv_vm_state.guest](https://registry.terraform.io/providers/windsorcli/hyperv/0.6.0/docs/data-sources/vm_state) | data source |
| [talos_machine_configuration.controlplane](https://registry.terraform.io/providers/siderolabs/talos/0.11.0/docs/data-sources/machine_configuration) | data source |
| [talos_machine_configuration.worker](https://registry.terraform.io/providers/siderolabs/talos/0.11.0/docs/data-sources/machine_configuration) | data source |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_allow_management_os"></a> [allow\_management\_os](#input\_allow\_management\_os) | Whether the host OS can use the bound NIC alongside VMs. Applies to External and Internal switches; rejected on Private and NAT | `bool` | `true` | no |
| <a name="input_cluster_endpoint"></a> [cluster\_endpoint](#input\_cluster\_endpoint) | Cluster control-plane API endpoint baked into every per-node machineconfig (e.g. https://192.168.0.10:6443). Required when instances include controlplane or worker roles. | `string` | `""` | no |
| <a name="input_cluster_name"></a> [cluster\_name](#input\_cluster\_name) | Talos cluster name. Baked into every per-node machineconfig. | `string` | `"talos"` | no |
| <a name="input_common_config_patches"></a> [common\_config\_patches](#input\_common\_config\_patches) | Cluster-wide Talos machine config patch (YAML string). Applied to every node's machineconfig. | `string` | `""` | no |
| <a name="input_context"></a> [context](#input\_context) | The windsor context id for this deployment. Typically set implicitly via TF\_VAR\_context; no need to pass in facet inputs. | `string` | `""` | no |
| <a name="input_context_id"></a> [context\_id](#input\_context\_id) | The windsor context id for this deployment. Alias for var.context. Typically set implicitly via TF\_VAR\_context; no need to pass in facet inputs. | `string` | `""` | no |
| <a name="input_controlplane_config_patches"></a> [controlplane\_config\_patches](#input\_controlplane\_config\_patches) | Controlplane-only Talos config patches, baked after common\_config\_patches and the module's own patches, so they win wherever both set the same key. An empty string, valid YAML, or several YAML documents separated by --- lines. | `string` | `""` | no |
| <a name="input_controlplane_disks"></a> [controlplane\_disks](#input\_controlplane\_disks) | Pool-level control-plane disks baked as UserVolumeConfig documents. Each entry sets device, selector, or size (GB), plus an optional name. | `list(any)` | `[]` | no |
| <a name="input_controlplane_vip"></a> [controlplane\_vip](#input\_controlplane\_vip) | When true, bake the cluster\_endpoint host into the control planes as the shared VIP. The host MUST be an IPv4 address no control plane uses. | `bool` | `false` | no |
| <a name="input_controlplane_volumes"></a> [controlplane\_volumes](#input\_controlplane\_volumes) | Raw volume strings (path or host:dest) baked as control-plane kubelet extraMounts on the path (part after ':' if present). | `list(string)` | `[]` | no |
| <a name="input_create_network"></a> [create\_network](#input\_create\_network) | Whether to create the virtual switch. If false, network\_name must reference an existing switch on the host | `bool` | `true` | no |
| <a name="input_destination_dir"></a> [destination\_dir](#input\_destination\_dir) | Directory on the Hyper-V host where per-node CIDATA seed ISOs are staged (e.g. C:\hyperv\images). When empty, no CIDATA ISOs are created. | `string` | `""` | no |
| <a name="input_extra_port_forwards"></a> [extra\_port\_forwards](#input\_extra\_port\_forwards) | Operator-supplied TCP additions applied on top of port\_forwards. Used by platform-hyperv to layer gateway.publish\_ports onto the always-on baseline (k8s/Talos APIs, gateway NodePorts). Overlap with port\_forwards is a validation error; pick non-conflicting bench-side ports | `map(number)` | `{}` | no |
| <a name="input_extra_udp_port_forwards"></a> [extra\_udp\_port\_forwards](#input\_extra\_udp\_port\_forwards) | Operator-supplied UDP additions; merge semantics match extra\_port\_forwards. Overlap with udp\_port\_forwards is a validation error | `map(number)` | `{}` | no |
| <a name="input_force_management_os_migration"></a> [force\_management\_os\_migration](#input\_force\_management\_os\_migration) | Acknowledges that destroying an External switch with allow\_management\_os migrates the host IP back to the NIC and can drop the host connection. Required for the provider to destroy such a switch | `bool` | `false` | no |
| <a name="input_guest_ipv4_timeout"></a> [guest\_ipv4\_timeout](#input\_guest\_ipv4\_timeout) | How long compute waits after creating a DHCP VM before reading guest IPs. A zero duration skips the wait. Instances with a declared ipv4 never wait. | `string` | `"5m"` | no |
| <a name="input_images"></a> [images](#input\_images) | Map of image references the module places on the host. url-mode fetches on the<br/>runner by default (runner\_download) and streams to the host; set false for a<br/>host-direct GET. local\_path-mode streams from the runner; host\_path-mode attests<br/>the file already exists. Instances reference an image by map key;<br/>destination\_path is the differencing-VHD parent. | <pre>map(object({<br/>    destination_path = string<br/>    keep_on_destroy  = optional(bool, false)<br/>    url              = optional(string)<br/>    checksum         = optional(string)<br/>    compression      = optional(string)<br/>    runner_download  = optional(bool, true)<br/>    local_path       = optional(string)<br/>  }))</pre> | `{}` | no |
| <a name="input_instances"></a> [instances](#input\_instances) | List of VM definitions. Use count > 1 to create pools (named {name}-1, {name}-2, …). Omit ipv4 for DHCP so outputs use Hyper-V integration-services addresses. | <pre>list(object({<br/>    name                 = string              # VM name (becomes prefix when count > 1)<br/>    count                = optional(number, 1) # Number of VMs. >1 stamps a pool with -1, -2 suffixes<br/>    role                 = optional(string)    # Role identifier for outputs (e.g. controlplane, worker)<br/>    image                = optional(string)    # Image reference: a key into var.images, or an absolute path on the host. Used as the differencing-VHD parent. When empty, a fresh dynamic VHDX of root_disk_size is created<br/>    generation           = optional(number, 2) # 1 (BIOS) or 2 (UEFI). Forces replacement when changed<br/>    secure_boot          = optional(bool, false)<br/>    secure_boot_template = optional(string) # UEFI Secure Boot template (gen 2 only). Common: MicrosoftWindows for Windows guests, MicrosoftUEFICertificateAuthority for broader Microsoft UEFI CA, OpenSourceShieldedVM. Leave unset to inherit Hyper-V default.<br/>    cpu                  = optional(number, 2)<br/>    memory               = optional(number, 4)  # Startup memory in GiB<br/>    memory_max           = optional(number)     # When set, dynamic memory is enabled with min=memory and max=memory_max<br/>    root_disk_size       = optional(number, 30) # Root disk size in GiB; used only when image is empty (fresh dynamic VHDX)<br/>    root_disk_path       = optional(string)     # Override path for the per-instance root VHDX. Defaults to vhd_dir\\<name>.vhdx<br/>    ipv4                 = optional(string)     # Guest IPv4. Omit for DHCP; outputs then use integration-services addresses<br/>    mac_address          = optional(string)     # Static MAC; leave unset for Hyper-V dynamic allocation<br/>    vlan_id              = optional(number)     # Access-mode VLAN ID<br/>    switch_name          = optional(string)     # Override the switch this VM's NIC binds to. Defaults to network_name<br/>    notes                = optional(string)<br/>    desired_state        = optional(string, "Running") # Desired power state (Off, Running)<br/>    shutdown_mode        = optional(string)            # turn_off (hard) or graceful; null preserves Hyper-V's default<br/>    # ISO mount: a key into var.images (use the resulting destination_path) or an absolute host path. Empty/null = no DVD.<br/>    dvd_iso_path  = optional(string)<br/>    boot_from_dvd = optional(bool, false) # When true and dvd_iso_path is set, gen 2 boot order leads with the DVD (install-from-ISO flow)<br/>    # Second DVD slot — cloud-init NoCloud / Windows unattend seed ISOs. Populated<br/>    # automatically by this module via var.cluster_name/talos_version/cluster_endpoint<br/>    # inputs when destination_dir is set; not passed directly.<br/>    # Not in boot_order — read by the guest at runtime via volume-label scan.<br/>  }))</pre> | `[]` | no |
| <a name="input_kubernetes_version"></a> [kubernetes\_version](#input\_kubernetes\_version) | Kubernetes version to install, with or without a leading v. The v form is the tag of the Kubernetes images. | `string` | `"v1.37.4"` | no |
| <a name="input_name_suffix"></a> [name\_suffix](#input\_name\_suffix) | Suffix for Hyper-V object names: the VM name and the default root VHDX filename. Keeps two contexts sharing one host from colliding. Output hostnames stay unsuffixed so Talos identity is unaffected. | `string` | `""` | no |
| <a name="input_nat_host_address"></a> [nat\_host\_address](#input\_nat\_host\_address) | IPv4 address assigned to the host vNIC, used as the gateway for VMs on the NAT subnet. Must lie inside nat\_internal\_address\_prefix. Defaults to cidrhost(prefix, 1) at the provider layer when null | `string` | `null` | no |
| <a name="input_nat_internal_address_prefix"></a> [nat\_internal\_address\_prefix](#input\_nat\_internal\_address\_prefix) | CIDR the NetNat instance routes for, e.g. 192.168.200.0/24. Required when switch\_type=NAT; rejected otherwise | `string` | `null` | no |
| <a name="input_nat_name"></a> [nat\_name](#input\_nat\_name) | Name of the NetNat instance paired with the switch. Required when switch\_type=NAT; rejected otherwise | `string` | `null` | no |
| <a name="input_net_adapter_names"></a> [net\_adapter\_names](#input\_net\_adapter\_names) | Host NIC names to bind an External switch to. Multiple entries form a NIC team. Required when switch\_type=External; ignored otherwise | `list(string)` | `[]` | no |
| <a name="input_network_cidr"></a> [network\_cidr](#input\_network\_cidr) | CIDR block of the network the switch participates in. Informational only; Hyper-V does not run DHCP. Used for sequential IP assignment when instances declare an IPv4 base | `string` | `null` | no |
| <a name="input_network_description"></a> [network\_description](#input\_network\_description) | Free-form description stored on the virtual switch by Hyper-V | `string` | `null` | no |
| <a name="input_network_dhcp"></a> [network\_dhcp](#input\_network\_dhcp) | When true, controlplane/worker CIDATA seeds request DHCP on the guest interface instead of a static address, and instances may omit ipv4. | `bool` | `false` | no |
| <a name="input_network_gateway"></a> [network\_gateway](#input\_network\_gateway) | Default route gateway written into each node's CIDATA network-config (cloud-init v2 gateway4 field). Required when destination\_dir is non-empty and network\_dhcp is false. | `string` | `null` | no |
| <a name="input_network_interface"></a> [network\_interface](#input\_network\_interface) | Link name the CIDATA network-config configures. Talos keeps the kernel name eth0 for a Hyper-V synthetic NIC. | `string` | `"eth0"` | no |
| <a name="input_network_name"></a> [network\_name](#input\_network\_name) | Name of the Hyper-V virtual switch. Defaults to windsor-{context\_id} when empty | `string` | `""` | no |
| <a name="input_network_nameservers"></a> [network\_nameservers](#input\_network\_nameservers) | DNS resolvers written into each node's CIDATA network-config (cloud-init v2 nameservers.addresses list). | `list(string)` | <pre>[<br/>  "1.1.1.1",<br/>  "8.8.8.8"<br/>]</pre> | no |
| <a name="input_port_forward_external_ip"></a> [port\_forward\_external\_ip](#input\_port\_forward\_external\_ip) | Bench-side listen IPv4 the forwards bind to. Defaults to 0.0.0.0 (any host NIC) | `string` | `"0.0.0.0"` | no |
| <a name="input_port_forward_firewall_enabled"></a> [port\_forward\_firewall\_enabled](#input\_port\_forward\_firewall\_enabled) | Whether to manage paired NetFirewallRule entries alongside each static mapping | `bool` | `true` | no |
| <a name="input_port_forward_name_prefix"></a> [port\_forward\_name\_prefix](#input\_port\_forward\_name\_prefix) | Prefix for derived firewall rule DisplayNames. Final name is <prefix>-<protocol>-<external\_port> | `string` | `"windsor-pf"` | no |
| <a name="input_port_forward_target_ip"></a> [port\_forward\_target\_ip](#input\_port\_forward\_target\_ip) | Internal IPv4 address the port forwards target by default. Required when any *\_port\_forwards input is non-empty. Typically the controlplane VM's IP on the NAT subnet. Per-port overrides go through port\_forward\_target\_overrides | `string` | `null` | no |
| <a name="input_port_forward_target_overrides"></a> [port\_forward\_target\_overrides](#input\_port\_forward\_target\_overrides) | Per-external-port target IPv4 override, keyed by external\_port (the same key used in port\_forwards / udp\_port\_forwards). When a port appears here, its rule lands at this IP instead of var.port\_forward\_target\_ip; ports not listed fall through to the default. Use to point per-node Talos API forwards (bench:50000+i) at distinct VM IPs without overriding the gateway / NodePort baseline | `map(string)` | `{}` | no |
| <a name="input_port_forwards"></a> [port\_forwards](#input\_port\_forwards) | Map of bench-side TCP listen port to internal (in-VM) port. Requires switch\_type=NAT. Merged with extra\_port\_forwards (extra\_port\_forwards wins on collision) | `map(number)` | `{}` | no |
| <a name="input_switch_type"></a> [switch\_type](#input\_switch\_type) | Hyper-V switch type. External binds to a host NIC, Internal exposes the host plus VMs, Private is VM-VM only, NAT pairs an Internal switch with a NetNat instance for outbound NAT and inbound port forwarding | `string` | `"Internal"` | no |
| <a name="input_talos_version"></a> [talos\_version](#input\_talos\_version) | Pinned Talos version (semver, no v-prefix). Required when instances include controlplane or worker roles. | `string` | `""` | no |
| <a name="input_udp_port_forwards"></a> [udp\_port\_forwards](#input\_udp\_port\_forwards) | UDP equivalent of port\_forwards. A host port can be doubled up across protocols (e.g. DNS on tcp+udp 53) | `map(number)` | `{}` | no |
| <a name="input_vhd_dir"></a> [vhd\_dir](#input\_vhd\_dir) | Default directory on the host where per-instance VHDXs are placed (e.g. C:\\hyperv\\vhds). Each instance gets <vhd\_dir>\\<name>.vhdx unless root\_disk\_path is set explicitly | `string` | `"C:\\hyperv\\vhds"` | no |
| <a name="input_worker_config_patches"></a> [worker\_config\_patches](#input\_worker\_config\_patches) | Worker-only Talos config patches, baked after common\_config\_patches and the module's own patches, so they win wherever both set the same key. An empty string, valid YAML, or several YAML documents separated by --- lines. | `string` | `""` | no |
| <a name="input_worker_disks"></a> [worker\_disks](#input\_worker\_disks) | Pool-level worker disks baked as UserVolumeConfig documents. Each entry sets device, selector, or size (GB), plus an optional name. | `list(any)` | `[]` | no |
| <a name="input_worker_volumes"></a> [worker\_volumes](#input\_worker\_volumes) | Raw volume strings (path or host:dest) baked as worker kubelet extraMounts on the path (part after ':' if present). | `list(string)` | `[]` | no |

## Outputs

| Name | Description |
|------|-------------|
| <a name="output_client_configuration"></a> [client\_configuration](#output\_client\_configuration) | Talos client configuration (CA cert + admin cert/key). Pass to cluster/talos as var.client\_configuration. |
| <a name="output_controlplanes"></a> [controlplanes](#output\_controlplanes) | Controlplane VMs formatted for cluster/talos (hostname, endpoint, node). Empty list until the guest reports an IP via Hyper-V integration services |
| <a name="output_instances"></a> [instances](#output\_instances) | Flat list of all VMs. Generic shape (name, hostname, ipv4, ipv6, status, type, image, role) matching compute/incus and compute/docker |
| <a name="output_machine_configurations"></a> [machine\_configurations](#output\_machine\_configurations) | Rendered Talos machineconfig per cluster node name, as baked into the CIDATA seed. Empty when cluster\_endpoint is empty. |
| <a name="output_machine_secrets"></a> [machine\_secrets](#output\_machine\_secrets) | Talos cluster identity. Pass to cluster/talos as var.machine\_secrets so it shares the same cluster CA. |
| <a name="output_network_managed"></a> [network\_managed](#output\_network\_managed) | True when the virtual switch was created by this module |
| <a name="output_network_name"></a> [network\_name](#output\_network\_name) | Name of the virtual switch the VMs attach to |
| <a name="output_network_type"></a> [network\_type](#output\_network\_type) | Hyper-V switch type (External, Internal, Private). Null when create\_network is false |
| <a name="output_tcp_port_forwards"></a> [tcp\_port\_forwards](#output\_tcp\_port\_forwards) | Map of installed TCP NAT port forwards keyed by bench-side external\_port. Empty when no port\_forwards are configured (e.g. non-NAT switch types) |
| <a name="output_udp_port_forwards"></a> [udp\_port\_forwards](#output\_udp\_port\_forwards) | Map of installed UDP NAT port forwards keyed by bench-side external\_port |
| <a name="output_workers"></a> [workers](#output\_workers) | Worker VMs formatted for cluster/talos (hostname, endpoint, node). Empty list until the guest reports an IP via Hyper-V integration services |
<!-- END_TF_DOCS -->
