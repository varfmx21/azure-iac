# NS-1 — Establish network segmentation boundaries

**Project:** ForgeTask — Security Engineering (Yellow Team)  
**Benchmark:** Microsoft Cloud Security Benchmark v2 (MCSB v2, preview)  
**Related risk:** R-03 — Cloud misconfiguration and exposed services  
**Status:** Implemented within the selected scope; some final validation evidence is pending.  
**Actual time spent:** 6 hours (research and implementation)

## 1. Problem

In NS-2, I implemented Private Endpoints for PostgreSQL and Key Vault and disabled their public network access. This reduced the exposure of both services to the Internet, but it did not restrict which workloads inside the AKS network could connect to them.

For example, if the frontend is compromised, it could try to establish a direct connection to PostgreSQL even though it does not need access to the database. The same applies to other pods inside the cluster. Authentication and authorization would still be required, but the network path would already be available.

The objective of NS-1 is to reduce these unnecessary connections, limit lateral movement and reduce the blast radius of a compromised workload. I wanted to achieve this without replacing the existing AKS cluster, changing the private endpoints from NS-2 or depending on additional Entra ID permissions in the Fontys tenant.

## 2. Decision

| Alternative | Trade-off | Decision |
|---|---|---|
| Network Security Groups (NSGs) only | Restrict traffic by IP address, subnet, protocol and port, but cannot select workloads by Kubernetes labels. | Selected for the private endpoint subnet, but not as the only solution. |
| Kubernetes Network Policies only | Provide workload-level filtering, but do not cover every network source or node-level communication. | Selected as a complementary control. |
| Azure CNI powered by Cilium | Provides enforcement of Kubernetes Network Policies while allowing the existing Azure CNI addressing model to be preserved. Node reimaging must be considered. | Selected as the dataplane and policy engine. |
| Calico | Another valid network policy engine, but would introduce a different implementation from the selected Cilium approach. | Not selected. |
| Azure Firewall or a new AKS cluster | Additional costs, migration work and complexity. | Deferred for this iteration. |

I decided to implement two layers of segmentation. The first is an NSG to control which network sources and ports can reach the private endpoint subnet. The second is Kubernetes Network Policies to control which application workloads can communicate with each other and with the private services.

I selected Cilium because creating a NetworkPolicy object does not automatically mean that it is enforced. AKS needs a compatible network policy engine to apply the rules. With Azure CNI powered by Cilium, I can keep the existing IP addressing model instead of migrating the cluster to Overlay or creating a new cluster.

This approach also fits the Azure for Students budget. The selected standard Network Policies do not require paid Advanced Container Networking Services (ACNS), and the permanent architecture does not require an additional firewall appliance or a new Entra directory.

## 3. MCSB v2 mapping

| Subcontrol | Implementation | Status |
|---|---|---|
| NS-1.1 — Create segmentation using VNet and subnets | Existing AKS subnet and dedicated private endpoint subnet created during NS-2. | Implemented within the selected architecture. |
| NS-1.2 — Restrict network traffic using NSG | Inbound NSG rules on the private endpoint subnet, allowing required AKS connections and denying other sources. | Implemented; positive and negative tests recorded. |
| Complementary workload microsegmentation | Kubernetes Network Policies for the `forgetask` namespace, using Cilium for enforcement. | Implemented; workload isolation and functional tests recorded. |

NS-1 complements NS-2 and IM-3. The network controls restrict connectivity, while identity, RBAC, database permissions and TLS remain separate layers of protection.

## 4. Target Desig

![architecture](image-31.png)

*Figure 1 — Target network segmentation of ForgeTask.*

The existing VNet uses `10.10.0.0/16`. The AKS nodes and application pods use `10.10.1.0/24`, and the private endpoints are located in `10.10.2.0/27`. PostgreSQL uses `10.10.2.4` and Key Vault uses `10.10.2.5` in the recorded environment.

### Traffic matrix

Before defining the rules, I identified the connections that ForgeTask needs for its current functionality.

| Source | Destination | Protocol / port | Decision |
|---|---|---|---|
| NGINX ingress | Frontend | TCP 3000 | Allow |
| NGINX ingress | Backend | TCP 8080 | Allow, for the current `/api` route |
| Frontend | Backend | TCP 8080 | Allow |
| Backend | PostgreSQL Private Endpoint | TCP 5432 | Allow |
| Node / CSI provider | Key Vault Private Endpoint | TCP 443 | Allow at NSG level |
| CSI provider | Microsoft Entra ID and dependencies | HTTPS 443 | Preserve existing connectivity |
| Pods in `forgetask` | CoreDNS | UDP/TCP 53 | Allow |
| Frontend | PostgreSQL / Key Vault | TCP 5432 / 443 | Deny |
| Unauthorized pod in `forgetask` | PostgreSQL / Key Vault | TCP 5432 / 443 | Deny |
| Unauthorized pod in `forgetask` | Backend / frontend | TCP 8080 / 3000 | Deny |
| Other network sources | Private endpoint subnet | Any | Deny unless explicitly allowed |

The frontend does not need a direct connection to the database or Key Vault. It communicates with the backend, which is responsible for accessing the database. The CSI provider handles secret retrieval separately. Keeping DNS available is important for application functionality, but resolving a service hostname does not mean that a connection to that service is authorized.

## 5. Validation Plan

| ID | Test | Expected outcome |
|---|---|---|
| NS1-T01 | Baseline connectivity from a diagnostic pod | Identify unnecessary connections before enforcement. |
| NS1-T02 | NSG configuration and positive regression | AKS subnet keeps the required private endpoint connectivity. |
| NS1-T03 | Independent NSG negative test | A source in another subnet cannot reach either private endpoint. |
| NS1-T04 | Cilium configuration and regression | Dataplane and policy engine enabled; nodes and workloads ready. |
| NS1-T05 | Unauthorized pod after Network Policies | DNS works; connections to application services and private endpoints are blocked. |
| NS1-T06 | Actual frontend connectivity | Backend reachable; PostgreSQL and Key Vault blocked. |
| NS1-T07 | Backend restart, CSI mount and functional test | Secrets can be mounted and application login remains functional. |
| NS1-T08 | NS-2 regression | Public access stays disabled and external data-plane access remains restricted. |
| NS1-T09 | CI/CD reproducibility | Terraform and application deployment reproduce the configuration. |

## 6. AS-IS analysis and NSG implementation

### Initial AKS configuration

I started by checking the network profile of AKS, the running pods, the existing NetworkPolicy objects and the NSGs using Azure CLI and kubectl.

| Observation | Initial result |
|---|---|
| Network plugin / dataplane | `azure` / `azure` |
| Network plugin mode | `null`, consistent with Azure CNI Node Subnet |
| Network policy engine | `none` |
| Existing NetworkPolicy | `kube-system/konnectivity-agent`; enforcement not demonstrated |
| Advanced networking | Disabled |
| AKS nodes | One Linux node, Kubernetes v1.36.4 |
| Service CIDR / DNS | `10.20.0.0/16` / `10.20.0.10` |
| Backend / frontend pod IPs | `10.10.1.17` / `10.10.1.9` |
| CSI provider / node IP | Both `10.10.1.4`; consistent with node-level networking, but hostNetwork output is not recorded here |
| NSG list in the main resource group | No rows displayed; this does not exclude AKS-managed NSGs in the node resource group |

The network policy engine was set to `none`. Even though Kubernetes already had a NetworkPolicy object in `kube-system`, I could not treat this as proof that the rules were being enforced.

The pod IPs also showed that the frontend and backend were using the same subnet, although they had different IP addresses. This helped me understand why a subnet-based NSG rule alone would not distinguish their roles.

### NS1-T01 — Baseline connectivity

I created a temporary diagnostic pod called `ns1-probe` inside the `forgetask` namespace. The pod has its own label, runs as a non-root user and does not automatically mount a service account token. It is not assigned the identity of the backend.

![Creation of the diagnostic pod](image-17.png)

*Figure 2 — Creation of the test pod inside the application namespace.*

I used this pod to check whether it could connect to the private endpoints and the internal application services.

![Baseline connectivity from the diagnostic pod](image-18.png)

*Figure 3 — Network connections from the test pod before segmentation.*

The results showed that the test pod could reach services that it did not need. This does not mean that it could read the database or Key Vault secrets. It only demonstrates that the network path was available, which increases the opportunities for lateral movement.

### NS1-T02 — NSG configuration and positive regression

I introduced the NSG on the dedicated private endpoint subnet. For this configuration, the subnet must have Private Endpoint Network Policies enabled for NSGs. Otherwise, associating an NSG does not necessarily enforce its rules against the private endpoint traffic.

The intended rules allow the AKS subnet to reach PostgreSQL on TCP 5432 and Key Vault on TCP 443, and deny other inbound traffic to the endpoint subnet. An explicit deny rule is important because Azure NSGs include a default rule allowing VNet traffic. NSGs are stateful, so return traffic for an allowed connection does not require a separate reverse allow rule.

![NSG rules in Azure](image-19.png)

*Figure 4 — Network security rules created in Azure for the private endpoints.*

After implementing the NSG, I repeated the connection tests from `ns1-probe`.

![Connectivity after applying the NSG](image-20.png)

*Figure 5 — The diagnostic pod still reaches the required private endpoint ports from the AKS subnet.*

At first, the results looked the same as before. However, this is expected because the NSG allows traffic from `10.10.1.0/24`. Both the backend and the diagnostic pod belong to this subnet. They do not have to share the same IP address for the same NSG rule to allow their connections.

This was an important part of the implementation: the NSG was not designed to distinguish Kubernetes workloads by their purpose. It controls the network boundary, so I still needed Network Policies to restrict individual pods.

### NS1-T03 — Independent NSG negative test

To test the NSG from a different network source, I created a temporary subnet inside the same VNet.

![Temporary test subnet](image-21.png)

*Figure 6 — Separate subnet used for the negative network test.*

I then created a container inside that subnet to attempt connections to the PostgreSQL and Key Vault private IP addresses.

![Diagnostic container in the separate subnet](image-22.png)

*Figure 7 — Test container deployed outside the allowed AKS subnet.*

![Connection results from the separate subnet](image-23.png)

*Figure 8 — Connection attempts to the private endpoints from the separate subnet.*

The connections from this subnet failed. Together with the successful connections from AKS in the previous test, this provides evidence that the services remain reachable from the permitted network while the tested external subnet is restricted.

I chose this method instead of testing from the Internet because a source on the Internet normally has no route to these private IPs. An Internet timeout alone would not demonstrate that the NSG was responsible for the restriction.

The separate subnet and container were created for testing, not as permanent application components. Their cleanup still needs to be confirmed in the documentation to avoid unnecessary resources and costs.

## 7. AKS Network Policies with Cilium

### Cilium configuration

The next part was enabling workload-level enforcement in AKS. The existing Azure CNI configuration was kept as the basis for the following change in `terraform/main.tf`:

```hcl
network_profile {
  network_plugin     = "azure"
  network_data_plane = "cilium"
  network_policy     = "cilium"
  service_cidr       = "10.20.0.0/16"
  dns_service_ip     = "10.20.0.10"
}
```

The purpose of this change is to use Cilium for packet forwarding and network policy enforcement without changing the existing addressing model. IPAM determines how IP addresses are allocated, while the dataplane determines how packets are forwarded and filtered.

Because my cluster has one node, a dataplane migration can affect availability while nodes are reimaged. The infrastructure plan and regional capacity therefore need to be considered when making the change. I kept the original service CIDR and DNS IP in the selected configuration.

### NS1-T04 — Cilium and application regression

The subsequent policy application and connectivity tests provide functional evidence of network policy enforcement. To complete the configuration evidence for T04, the direct AKS network profile output and Cilium agent/node readiness output still need to be attached. I have not recorded a separate migration transcript in this document.

The following commands can be used to capture that evidence:

```bash
az aks show -g "$RG" -n "$AKS" \
  --query '{State:provisioningState,Dataplane:networkProfile.networkDataplane,Policy:networkProfile.networkPolicy,Mode:networkProfile.networkPluginMode}' -o table
kubectl get nodes -o wide
kubectl get ds -n kube-system
kubectl get pods -n "$NS" -o wide
```

### Network Policy design

I used four standard Kubernetes Network Policies in the `forgetask` namespace:

| Policy | Purpose |
|---|---|
| `allow-dns` | Allows the application namespace to resolve service hostnames through CoreDNS. |
| `allow-frontend` | Allows traffic from the ingress controller to the frontend on port 3000 and frontend traffic to the backend on port 8080. |
| `allow-backend` | Allows backend traffic from the frontend and ingress, and outbound traffic to PostgreSQL on port 5432. |
| `default-deny` | Isolates regular application pods for ingress and egress except where another policy explicitly allows a connection. |

Unlike an NSG, Kubernetes Network Policies do not have numerical rule priorities. The allow rules are additive, which means that `allow-dns` can permit DNS even when the default deny policy selects all pods in the namespace.

The policies use namespace and pod labels to identify the intended workloads. For PostgreSQL, the design uses its private endpoint address `10.10.2.4/32` instead of allowing the complete endpoint subnet. This limits the backend's database connection to the specific destination and port. If the private endpoint IP changes, this rule must be updated.

I did not add direct Key Vault egress for the regular application containers. The existing Secrets Store CSI integration handles secret retrieval, and the node-level network path must remain available. This is why I did not apply a default deny policy to `kube-system` or to the ingress controller namespace.

![Application network policies applied in AKS](image-24.png)

*Figure 9 — Network Policies applied for workload microsegmentation.*

The existence of these policies is not sufficient evidence on its own. I therefore repeated the network tests to check the actual behavior.

## 8. Security testing after enforcement

### NS1-T05 — Unauthorized pod connectivity

First, I checked whether the diagnostic pod could still resolve the PostgreSQL and Key Vault hostnames.

![DNS resolution from the diagnostic pod](image-25.png)

*Figure 10 — DNS resolution remains available after applying the policies.*

DNS was still working, which confirms that the DNS allow rule preserves name resolution.

![Blocked connections from the diagnostic pod](image-26.png)

*Figure 11 — Connections from the diagnostic pod to the private endpoints and application services are blocked.*

Unlike the earlier tests, `ns1-probe` could no longer reach PostgreSQL or Key Vault. It also could not reach the frontend or backend services directly. This demonstrates that the pod is now restricted at the workload level even though it belongs to the AKS subnet permitted by the NSG.

### NS1-T06 — Actual frontend connectivity

I also tested the real frontend container instead of relying only on a generic diagnostic pod. This is important because the frontend has a specific label and is allowed to communicate with the backend.

![Frontend positive and negative connectivity tests](image-27.png)

*Figure 12 — The frontend reaches the backend, while direct connections to PostgreSQL and Key Vault fail.*

The frontend successfully connected to the backend using its IP and port. However, the connections to PostgreSQL and Key Vault were blocked. This is the expected result because the frontend does not need direct access to either service.

This test shows that the policies are not just blocking all traffic: they preserve the connection that the frontend needs while removing unnecessary connections to sensitive services.

### NS1-T07 — Fresh CSI mount and functional validation

After restricting the application network, I needed to verify that the backend could still use the secrets from Key Vault. I updated the backend pod and checked the CSI mount status.

![Backend pod update and CSI mount](image-30.png)

*Figure 13 — Backend pod update and verification of the mounted CSI secrets.*

According to the recorded result, the CSI mount was working after the backend update. This is important because NS-1 should not break the Workload Identity and CSI mechanism that I implemented during the BoK and protected with Private Link in NS-2.

I then tested the application login with the existing authentication flow.

![Application sign-in test](image-28.png)

*Figure 14 — Sign-in test after applying the Network Policies.*

![Successful application sign-in](image-29.png)

*Figure 15 — Successful access to the ForgeTask application after segmentation.*

The sign-in was successful. This provides a functional positive test alongside the negative connectivity tests. It supports the conclusion that the required application and secret retrieval flows remain available. The evidence here covers login; I have not separately recorded signup and logout results in this iteration.

### NS1-T08 — NS-2 regression

NS-1 is an additional security layer and should not undo the protections implemented in NS-2. The public access flags and external data-plane negative tests should be checked again after the network changes.

```bash
DB=$(az postgres flexible-server list -g "$RG" --query '[0].name' -o tsv)
az postgres flexible-server show -g "$RG" -n "$DB" --query network.publicNetworkAccess -o tsv
az keyvault show -g "$RG" -n kv-forgetask-secrets --query properties.publicNetworkAccess -o tsv
```

**Status:** Pending recorded evidence. The expected result is `Disabled` for both services, with external access rejected for network-related reasons. No new external test result is claimed here.

## 9. Reproducibility and CI/CD

To preserve the network policies during future deployments, the selected approach is to store them in `k8s/network-policies.yaml` and apply them in `.github/workflows/deploy-app.yml` after the namespace and ingress controller are available and before the application workloads are deployed.

The following workflow step checks that Cilium is configured before applying the policies:

```yaml
      - name: Apply application network policies
        run: |
          DATAPLANE=$(az aks show -g "$RG" -n "$AKS" --query networkProfile.networkDataplane -o tsv)
          POLICY=$(az aks show -g "$RG" -n "$AKS" --query networkProfile.networkPolicy -o tsv)
          test "$DATAPLANE" = "cilium"
          test "$POLICY" = "cilium"
          kubectl apply -f iac/k8s/network-policies.yaml
```

This is useful because the pipeline should not silently deploy policy objects into a cluster without the expected enforcement engine. Terraform and Kubernetes manifests also make the intended configuration easier to review and reproduce.

**NS1-T09 status:** The integration is documented above, but this report does not yet include a successful post-change pipeline run or a final Terraform plan. These should be added before claiming complete CI/CD reproducibility.

### Validation results summary

| ID | Recorded result | Evidence / status |
|---|---|---|
| NS1-T01 | Unnecessary internal connections available before segmentation. | Figures 2–3 — baseline recorded |
| NS1-T02 | NSG configured; permitted AKS connections remain available. | Figures 4–5 — passed |
| NS1-T03 | Connections from the separate test subnet failed. | Figures 6–8 — passed as reported |
| NS1-T04 | Policy application and behavior demonstrated; direct Cilium migration and node/agent readiness outputs not attached. | Figure 9 and T05–T07 — partial evidence |
| NS1-T05 | DNS works; unauthorized service connections blocked. | Figures 10–11 — passed |
| NS1-T06 | Frontend reaches backend but not PostgreSQL or Key Vault. | Figure 12 — passed |
| NS1-T07 | Backend updated, CSI mount working and login successful. | Figures 13–15 — passed for recorded scope; signup/logout not separately evidenced |
| NS1-T08 | No new public-access regression results recorded. | Pending evidence |
| NS1-T09 | Workflow integration described; no final pipeline run or Terraform plan attached. | Pending evidence |

## 10. Residual risks and learning reflection

With NS-1, the private endpoint subnet is restricted at the network level, and the application pods have a more specific set of allowed connections. The tests show that a generic pod in the `forgetask` namespace cannot reach the same services that it could before, while the frontend can still communicate with the backend and the application login remains functional.

However, this does not eliminate lateral movement completely. The NSG still allows the AKS subnet to reach the required endpoint ports, and the Kubernetes Network Policies are limited to the `forgetask` namespace. Workloads in other namespaces, hostNetwork workloads, compromised nodes or administrators able to modify labels and policies remain outside some of these protections. Database authentication, Key Vault RBAC, TLS and application authorization are still required.

For the current scope I did not introduce cluster-wide segmentation or a dedicated Azure Firewall. The public application ingress also remains a separate task under NS-6. The risk R-03 has been further mitigated, but its residual likelihood and impact should be reassessed against the original BoK risk matrix after the remaining controls and validation.

One of the main things I learned during this implementation was the difference between infrastructure segmentation and workload microsegmentation. My first test after applying the NSG still allowed the diagnostic pod to connect because it was in the authorized subnet. By creating a second test source and then applying Network Policies, I could evaluate both layers separately. This helped me understand why a private network is not automatically a trusted network.

For LO3, the relevant technical work is configuring network segmentation and policy enforcement, interpreting TCP and DNS results, and preserving the CSI integration. For LO4, the relevant evidence is the comparison of alternatives, the traffic matrix, the positive and negative tests, and the explanation of the remaining risks and budget limitations.

### Implementation time

**Actual total time spent: 6 hours.** This includes the research and practical implementation of NS-1, including the tests carried out while implementing the control. No separate time breakdown was recorded, so I report the total rather than estimating individual activities retrospectively.

## 11. Official references

- Microsoft Cloud Security Benchmark v2 — Network Security: https://learn.microsoft.com/en-us/security/benchmark/azure/mcsb-v2-network-security#ns-1-establish-network-segmentation-boundaries
- Microsoft — NSG overview: https://learn.microsoft.com/en-us/azure/virtual-network/network-security-groups-overview
- Microsoft — Secure Private Link: https://learn.microsoft.com/en-us/azure/private-link/secure-private-link
- Microsoft — Manage endpoint network policies: https://learn.microsoft.com/en-us/azure/private-link/disable-private-endpoint-network-policy
- Microsoft — Update Azure CNI IPAM and dataplane: https://learn.microsoft.com/en-us/azure/aks/update-azure-cni
- Microsoft — Cilium in AKS: https://learn.microsoft.com/en-us/azure/aks/azure-cni-powered-by-cilium
- Microsoft — AKS network policies: https://learn.microsoft.com/en-us/azure/aks/use-network-policies
- Kubernetes — Network Policies: https://kubernetes.io/docs/concepts/services-networking/network-policies/
- Terraform AzureRM — AKS cluster: https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/kubernetes_cluster
- Terraform AzureRM — Subnet: https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/subnet
- Repository: https://github.com/varfmx21/azure-iac

## Appendix A — Diagnostic pod and network policy configuration

The following configuration is retained from the implementation notes for reproducibility. Check the current resource names, labels and endpoint addresses before reusing it. The recorded test results above, rather than the presence of these manifests alone, are the evidence of the control's behavior.

### Diagnostic pod

```bash
kubectl apply -f - <<'YAML'
apiVersion: v1
kind: Pod
metadata:
  name: ns1-probe
  namespace: forgetask
  labels:
    app: ns1-probe
spec:
  automountServiceAccountToken: false
  restartPolicy: Never
  containers:
    - name: probe
      image: busybox:1.37
      command: ["sleep", "3600"]
      securityContext:
        runAsNonRoot: true
        runAsUser: 1001
        allowPrivilegeEscalation: false
        capabilities:
          drop: ["ALL"]
        seccompProfile:
          type: RuntimeDefault
YAML
kubectl wait -n "$NS" --for=condition=Ready pod/ns1-probe --timeout=120s
```

### Kubernetes Network Policies (`k8s/network-policies.yaml`)

```yaml
# DNS for all regular pods in the application namespace.
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-dns
  namespace: forgetask
spec:
  podSelector: {}
  policyTypes: [Egress]
  egress:
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
          podSelector:
            matchLabels:
              k8s-app: kube-dns
      ports:
        - {protocol: UDP, port: 53}
        - {protocol: TCP, port: 53}
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-frontend
  namespace: forgetask
spec:
  podSelector:
    matchLabels:
      app: forgetask-frontend
  policyTypes: [Ingress, Egress]
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: ingress-nginx
          podSelector:
            matchLabels:
              app.kubernetes.io/name: ingress-nginx
              app.kubernetes.io/component: controller
      ports:
        - {protocol: TCP, port: 3000}
  egress:
    - to:
        - podSelector:
            matchLabels:
              app: forgetask
      ports:
        - {protocol: TCP, port: 8080}
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-backend
  namespace: forgetask
spec:
  podSelector:
    matchLabels:
      app: forgetask
  policyTypes: [Ingress, Egress]
  ingress:
    - from:
        - podSelector:
            matchLabels:
              app: forgetask-frontend
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: ingress-nginx
          podSelector:
            matchLabels:
              app.kubernetes.io/name: ingress-nginx
              app.kubernetes.io/component: controller
      ports:
        - {protocol: TCP, port: 8080}
  egress:
    - to:
        - ipBlock:
            cidr: 10.10.2.4/32
      ports:
        - {protocol: TCP, port: 5432}
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny
  namespace: forgetask
spec:
  podSelector: {}
  policyTypes: [Ingress, Egress]
```
