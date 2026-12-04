# NS-6 — Deploy web application firewall

**Project:** ForgeTask — Security Engineering (Yellow Team), Fontys AV-CSP  
**Benchmark:** Microsoft Cloud Security Benchmark v2 (preview)  
**Related BoK risks:** R-01 and R-09 (web application threats)  
**Status:** Implemented within the selected lab scope; validation limitations documented  
**Implementation branch:** `security/ns-6`  
**Actual time spent:** 6 hours (research, implementation and troubleshooting)

## 1. Problem

After implementing NS-2 and NS-1, I protected PostgreSQL and Key Vault with private connectivity and restricted the network flows between the application workloads. However, the public entry point of ForgeTask was still an ingress-nginx controller behind an Azure Load Balancer. Both the frontend (`/`) and the API (`/api`) were reachable over HTTP without a WAF.

The problem is that an NSG or a Kubernetes NetworkPolicy can filter traffic based on IP addresses, ports and workload selectors, but cannot distinguish a normal HTTP request from one containing a SQL injection or XSS pattern. Both requests can use the same allowed network connection.

My objective for NS-6 was to inspect web requests before they reach ForgeTask, encrypt the client connection, and replace the old public entry point to reduce the possibility of bypassing the WAF. This complements the previous network controls rather than replacing them.

## 2. Decision

| Alternative | Trade-off | Decision |
|---|---|---|
| Keep ingress-nginx and add another proxy | Fewer initial changes, but retains a retired ingress component and a possible bypass path | Not selected |
| Azure Front Door Premium with WAF | Global edge protection, additional origin-protection design and recurring cost | Not selected for my regional lab |
| Application Gateway for Containers with WAF | Kubernetes-native alternative requiring a different integration and regional/cost review | Deferred |
| Azure Application Gateway WAF_v2 with AGIC | Regional managed WAF, integration with the existing VNet and AKS, recurring gateway cost | Selected |

I selected Application Gateway WAF_v2 because it fits the architecture proposed in my BoK and allows me to reuse my existing Azure CNI environment in Denmark East. AGIC (Application Gateway Ingress Controller) observes Kubernetes Ingress resources and updates the gateway routing when application endpoints change. This avoids manually configuring backend pod IP addresses, which can change during a deployment.

Another reason to replace ingress-nginx is that the community project was retired in March 2026. Keeping an unmaintained ingress component would introduce an additional security concern.

For the WAF rules I selected Microsoft Default Rule Set (DRS) 2.2, starting with Detection mode and then moving to Prevention. I also intended to implement a custom login rate-limit rule, but the Azure deployment rejected that configuration in my region. I describe this limitation in section 6.

Because I use Azure for Students, I chose to operate the gateway during lab and testing sessions rather than keep it running continuously. Stopping it when it is not needed is my operational cost-control strategy; the public IP, logs and other independent resources may still generate charges. I did not need to move my subscription to a different Entra directory for this design.

## 3. MCSB v2 mapping

| Requirement | Implementation | Status |
|---|---|---|
| NS-6.1 — Select an Azure WAF service | Application Gateway WAF_v2 | Implemented |
| NS-6.1 — Configure appropriate rules | Microsoft DRS 2.2 | Implemented and tested for selected SQLi and XSS patterns |
| NS-6.1 — Configure appropriate rules (custom) | Login rate limiting | Deferred after deployment restriction |
| NS-6.1 — Configure policy mode | Detection followed by Prevention | Validated |
| NS-6.1 — Associate policy with endpoint | Gateway WAF policy and migration away from the old ingress | Implemented; see bypass test scope |
| Complementary protection | TLS at the public gateway and HTTP redirect | Validated using a lab CA |
| Complementary monitoring | WAF and access logs in Log Analytics | WAF events evidenced; supports later logging controls |

The main WAF objective was achieved for the tested requests. This does not mean that every possible WAF feature has been implemented or that the environment is fully compliant with MCSB v2.

## 4. Target Design

![Target architecture for NS-6](image-41.png)

*Figure 1 — Target architecture showing the Application Gateway WAF in the ForgeTask environment.*

I selected a dedicated subnet (`10.10.3.0/24`) for Application Gateway. This range does not overlap the AKS subnet (`10.10.1.0/24`) or the private endpoint subnet (`10.10.2.0/27`) and follows the recommended sizing for Application Gateway v2.

The gateway acts as a Layer 7 reverse proxy. It receives the public HTTP/HTTPS requests and routes them to the Next.js frontend or Spring Boot backend. AGIC manages the Kubernetes-related routing configuration. PostgreSQL and Key Vault continue to use their existing Private Endpoints and the NSG created during NS-1.

| Source | Destination | Protocol / port | Intended action |
|---|---|---|---|
| Client | Application Gateway | HTTPS 443 | Inspect and allow legitimate requests |
| Client | Application Gateway | HTTP 80 | Redirect to HTTPS |
| Application Gateway subnet | Frontend | HTTP 3000 | Allow through NetworkPolicy |
| Application Gateway subnet | Backend | HTTP 8080 | Allow through NetworkPolicy |
| Frontend | Backend | HTTP 8080 | Preserve NS-1 allow rule |
| Backend | PostgreSQL PE | TCP 5432 | Preserve NS-1/NS-2 allow rule |
| Node-side CSI provider | Key Vault PE | HTTPS 443 | Preserve existing path and identity |
| Internet | Old NGINX endpoint / direct application service | Any | Remove public bypass |
| Application Gateway subnet | Private endpoint subnet | TCP 5432 / 443 | Deny under the existing PE NSG |

TLS terminates at the gateway. This allows the WAF to inspect the HTTP request after decryption. In this iteration the internal connections from the gateway to the pods remain HTTP. Therefore, I am not claiming end-to-end TLS. The table describes the intended traffic flows; not every flow was independently retested in this iteration.

## 5. Validation Plan

I used positive and negative tests to compare the original environment with the protected environment. The main idea was to verify that legitimate traffic still works and that the WAF can identify and block selected malicious request patterns.

| ID | Test | Expected outcome |
|---|---|---|
| NS6-T01 | Baseline ingress and services | Original public HTTP route identified |
| NS6-T02 | Gateway provisioning, WAF policy, AGIC and backend health | Gateway and policy enabled; controller working; backends healthy |
| NS6-T03 | Client TLS, HTTP redirect and routing | Certificate and hostname verified; HTTPS route responds |
| NS6-T04 | Detection mode | Rule matches logged without WAF blocking |
| NS6-T05 | Prevention mode | Selected markers blocked; benign control allowed; logs correlated |
| NS6-T06 | Login rate limiting | Excess requests blocked by the custom rule |
| NS6-T07 | WAF bypass | Old public IP no longer serves ForgeTask; no alternative public application route |
| NS6-T08 | Full functional regression | Signup, login, logout, CSI and NS-1/NS-2 controls verified |
| NS6-T09 | IaC and deployment workflow | Successful deployment; secure route preserved; no unexpected Terraform drift |

Due to the available time and the regional restriction, I did not complete every planned test. I kept the original test identifiers and recorded the actual coverage in section 8 instead of treating untested cases as passed.

## 6. Implementation and evidence

### 6.1 NS6-T01 — AS-IS analysis

![Original ingress, services, network policies and Helm resources](image-31.png)

*Figure 2 — Baseline of the public ingress and existing Kubernetes controls.*

Before changing the infrastructure, I inspected my Kubernetes Ingress, Services, NetworkPolicies and Helm releases. The output shows the `ingress-nginx-controller` with the external IP `9.205.172.118`. I could also see the four NetworkPolicies implemented during NS-1 and the existing ingress-nginx Helm installation.

This was my reference for the migration. The old public path used an Azure Load Balancer and ingress-nginx but did not have a WAF inspecting the requests. Having the IP recorded also allowed me to test the previous entry point after migrating to Application Gateway.

### 6.2 NS6-T02 — Application Gateway and WAF policy

I used `terraform/web-application-firewall.tf` for the new infrastructure. The design includes the dedicated subnet, a Standard static public IP with a DNS label, Application Gateway WAF_v2, a WAF policy, Log Analytics and diagnostic settings.

I started with Detection mode to observe which rules were matched before enabling the blocking behavior.

![Terraform deployment error for the custom rate-limit rule](image-32.png)

*Figure 3 — Deployment error encountered when configuring the rate-limit rule in Denmark East.*

One problem I found during the Terraform apply was that Azure rejected the custom rate-limit rule in my Denmark East deployment. The rule was intended to limit excessive requests to the application's authentication endpoint.

Instead of migrating the entire environment or spending more time troubleshooting an additional feature, I commented out that rule and continued with the managed WAF rules. This was a scope decision: the main objective of NS-6 was still achievable without the custom rule. I have not established whether the restriction affects every possible WAF configuration in that region.

![Application Gateway status after retrying Terraform](image-33.png)

*Figure 4 — Application Gateway status after retrying the deployment without the unsupported custom rule.*

After adjusting the configuration, I ran the Terraform apply again and checked the Application Gateway status. This confirmed that I could continue with the gateway integration rather than abandon the WAF implementation.

I also inspected the WAF policy using Azure CLI. The initial result was:

```text
Mode: Detection
State: Enabled
ruleSetType: Microsoft_DefaultRuleSet
ruleSetVersion: 2.2
ruleGroupOverrides: []
```

The output also contained `computedDisabledRules`. These are reported by Azure for the effective rule configuration and should not be confused with explicit rule-group overrides. I did not independently verify every individual rule or claim that all signatures in DRS 2.2 are active.

### 6.3 AKS integration and segmentation

![AGIC running in AKS](image-34.png)

*Figure 5 — Application Gateway Ingress Controller running inside the existing AKS cluster.*

I integrated Application Gateway with AKS using AGIC. I learned that the gateway handles the actual HTTP traffic and WAF inspection, while AGIC manages the routing configuration based on the Kubernetes resources.

This also introduces an important Terraform consideration: if Terraform and AGIC both manage the same dynamic backend pools, listeners or routing rules, subsequent infrastructure deployments can overwrite controller-managed configuration. The intended ownership is to keep the infrastructure and WAF policy in Terraform while AGIC reconciles the routing. A fresh Terraform plan is still required to demonstrate that there is no unexpected drift.

The existing NS-1 policies need to allow the gateway subnet to access the frontend on port 3000 and the backend on port 8080. Unlike the previous ingress controller, Application Gateway is not a Kubernetes pod, so its subnet CIDR is the appropriate source selector in this design.

The subsequent HTTPS and WAF tests show that the public route can respond. I did not retain a separate backend-health output or a complete post-migration NetworkPolicy test in this document, so I cannot independently confirm both backend pools from this evidence alone.

### 6.4 NS6-T03 — TLS and application routing

I configured the HTTPS entry point using the gateway hostname and a certificate issued by my own ForgeTask Lab CA. This allowed me to verify TLS in a controlled environment without purchasing a domain or relying on a publicly trusted certificate.

![HTTP-to-HTTPS redirection test](image-35.png)

*Figure 6 — Test of redirection from the HTTP entry point to HTTPS.*

The redirection is important because users should access the encrypted entry point rather than send credentials over the original HTTP route. I then tested the HTTPS connection with `curl --cacert`, explicitly trusting my lab CA instead of disabling certificate verification.

```bash
curl --cacert "$TLS_DIR/ca.crt" -v "https://$APP_HOST/" -o /dev/null
```

Relevant output from my test:

```text
SSL connection using TLSv1.3 / TLS_AES_256_GCM_SHA384
Server certificate:
  subject: CN=forgetask-waf-w9lsxv.denmarkeast.cloudapp.azure.com
  start date: Dec 2 20:48:56 2026 GMT
  expire date: Jan 1 20:48:56 2027 GMT
  issuer: CN=ForgeTask Lab CA
  subjectAltName: hostname matches
OpenSSL verify result: 0
SSL certificate verified via OpenSSL.
HTTP/1.1 307 Temporary Redirect
location: /login
```

The negotiated TLS version was TLS 1.3, the Subject Alternative Name matched the gateway hostname, and OpenSSL verified the certificate against my lab CA. This proves that the client connection was encrypted and that the server certificate was trusted by this testing client.

The HTTP 307 in the HTTPS test is the application's redirect to `/login`, not the HTTP-to-HTTPS redirect itself. It also shows that a normal request reached the application route. A public CA certificate and a renewal process are still required for normal external users. The private certificate keys must remain outside the repository.

## 7. Security testing

### NS6-T04 — Detection mode

I sent controlled XSS and SQL injection marker requests to my own application using a query parameter. I used this approach to trigger WAF inspection without attempting to modify or extract application data.

![Marker requests sent to ForgeTask in Detection mode](image-36.png)

*Figure 7 — Controlled requests used to trigger managed WAF rules in Detection mode.*

The objective was not to prove that the backend was vulnerable to SQL injection or XSS. I wanted to check whether the WAF recognized the request patterns and generated security events while it was configured not to block them.

![Detection mode events in Azure Log Analytics](image-37.png)

*Figure 8 — WAF log entries showing managed-rule matches during Detection mode.*

In Azure Log Analytics I could see the rule matches generated by the managed rules. For the SQL injection request, rule `942100` detected the pattern through libinjection. The request accumulated an anomaly score of 5 and the evaluation rule `949110` recorded the detection.

This is why I started in Detection: I could see the effect of the rules before enforcing them. In a production environment, this stage would also require a longer review of legitimate application traffic and possible false positives.

### NS6-T05 — Prevention mode

After the Detection test, I switched the WAF to Prevention and repeated the same marker requests. I also sent a normal request as a positive control.

![XSS, SQL injection and normal requests in Prevention mode](image-39.png)

*Figure 9 — Comparison of HTTP responses for the XSS marker, SQL injection marker and benign request.*

The first two requests returned HTTP 403 while the normal request returned HTTP 307. The normal response is expected because ForgeTask redirects an unauthenticated user to `/login`. This shows that the gateway was not simply rejecting all traffic.

![WAF events and blocking rules in Prevention mode](image-38.png)

*Figure 10 — Log Analytics evidence of the matching rules and the final blocking action.*

The HTTP 403 response alone would not have been sufficient to prove WAF enforcement, because the application could also return a 403 for authorization reasons. I correlated the responses with the WAF logs using their timestamps, rule IDs and transaction IDs.

| Scenario | Mode | HTTP result | Rule IDs / action | Anomaly score |
|---|---|---|---|---:|
| Normal request `GET /` | Prevention | 307, allowed | No WAF match reported; access log only | — |
| SQL injection marker | Detection | Allowed; exact status not recorded | 942100 → 949110, Matched → Detected | 5 |
| XSS marker | Prevention | 403, blocked | 941100, 941110, 941160 → 949110, Matched → Blocked | 15 |
| SQL injection marker | Prevention | 403, blocked | 942100 → 949110, Matched → Blocked | 5 |

The anomaly score explains why different numbers of rule matches can lead to the same blocking result. In these tests the SQL injection marker matched one rule and reached a score of 5. The XSS marker matched three rules and reached a score of 15. Both were blocked by the final anomaly evaluation rule `949110`.

For reproducibility, I retained the original log correlation details:

| Scenario | Timestamp (UTC, as recorded) | Transaction ID |
|---|---|---|
| SQL injection — Detection | 2026-12-02 22:11:31 | `362da4b5d0c98d29fd103743b0641f8c` |
| XSS — Prevention | 2026-12-02 22:31:45 | `5149a836f6de0976855dfa62556b7163` |
| SQL injection — Prevention | 2026-12-02 22:32:14 | `d9a0f8179955ee53ae308adbc141299d` |

The successful comparison gives me evidence that the WAF can detect and block the selected malicious patterns while allowing the benign request. It does not prove that every type of attack is blocked or that the application code is secure.

### NS6-T06 — Login rate limiting (deferred)

I did not execute this test because the deployment rejected the intended rate-limit configuration in my region. The custom rule is therefore not part of the validated protection.

A future alternative is to investigate WAF feature availability or add login throttling at the Spring Boot application layer. The previous ingress-nginx rate-limit annotation is not an appropriate solution for the new AGIC ingress. I also need to consider account-based protections and the effect of shared client IP addresses before selecting a threshold.

### NS6-T07 — WAF bypass

![Comparison of the new gateway and previous public ingress IP](image-40.png)

*Figure 11 — External connectivity comparison between the new WAF route and the old public IP.*

After migrating to Application Gateway, I tested the new gateway and the previously recorded public IP. The first result corresponds to the WAF entry point; my recorded comparison shows that the new route works while the old IP no longer serves the application.

This test is important because deploying a WAF would not be sufficient if users could still access ForgeTask directly through the old ingress and avoid inspection. It provides evidence for removal of the tested public path. A complete inventory of public LoadBalancer/NodePort services and ingress resources is still needed to exclude every alternative path. The AKS API and outbound public IP are separate resources and should not be removed as part of this test.

### NS6-T09 — Reproducibility and CI/CD

![Successful deployment workflow with the new HTTPS URL](image-42.png)

*Figure 12 — CI/CD execution reporting the new secure application URL.*

I adapted the deployment workflow to use the new application entry point. The successful workflow recorded the following URL:

```text
Application URL: https://forgetask-waf-w9lsxv.denmarkeast.cloudapp.azure.com
```

This is useful evidence that the workflow can deploy using the new configuration. It does not by itself prove that a new cluster can recreate its TLS secret, that all old ingress resources are absent, or that Terraform has no drift after AGIC reconciliation. These remain separate checks.

## 8. Validation summary

| Test | Actual result | Evidence / limitation |
|---|---|---|
| NS6-T01 | Completed | Figure 2: original ingress and policies identified |
| NS6-T02 | Implemented; partially validated | Figures 3–5 and policy output; independent health of both backend pools not recorded |
| NS6-T03 | Passed within lab scope | Figure 6 and curl output: redirection and verified TLS 1.3 using the lab CA; HTTPS returned 307 |
| NS6-T04 | Passed | Figures 7–8: managed-rule detection recorded |
| NS6-T05 | Passed | Figures 9–10: XSS and SQLi blocked, benign request allowed, log correlation recorded |
| NS6-T06 | Deferred | Figure 3: deployment rejected the intended rate-limit rule |
| NS6-T07 | Tested, limited coverage | Figure 11: old IP comparison; comprehensive public service inventory not retained |
| NS6-T08 | Not fully evidenced | Full signup/login/logout, fresh CSI mount and NS-1/NS-2 regression not recorded for this iteration |
| NS6-T09 | Partially validated | Figure 12: successful workflow; no fresh drift-free plan or clean-cluster recreation evidence |

The main security objective of NS-6 is implemented for the tested application path. I did not mark tests without sufficient evidence as passed. The remaining checks can be included in the final security validation phase rather than repeating the entire implementation.

## 9. Residual risks and operational considerations

- **Application security:** The WAF reduces exposure to known request patterns but does not fix broken authorization, insecure business logic, or vulnerable dependencies. Secure coding and vulnerability management are still necessary.
- **Rate limiting:** The intended login rate-limit rule was not deployed. Automated login abuse remains a risk and requires a separate mitigation; MFA and account-based throttling can complement the WAF.
- **TLS:** Only client-to-gateway TLS has been demonstrated. The internal HTTP hops are not encrypted in this design. The lab CA is not publicly trusted, and the server certificate expires on 1 January 2027. Certificate renewal and private-key protection need an operational procedure.
- **Network and bypass coverage:** The old ingress IP was tested, but complete public entry-point enumeration and regression of NS-1 and NS-2 remain to be evidenced. Full DDoS protection and AKS management-plane restrictions are outside this iteration.
- **WAF tuning:** Two attack markers and one benign request are not enough to determine the overall false-positive or false-negative rate. Further testing and controlled tuning are required.
- **Reproducibility:** A successful deployment workflow does not guarantee a clean Terraform plan or automated certificate provisioning. The ownership boundary between Terraform and AGIC needs continued review.
- **Cost and sustainability:** My operating strategy is to stop the gateway between authorized testing sessions and verify its state. Independent resources and log ingestion may still generate charges. This reduces unnecessary cloud consumption, but the lab is not continuously available.
- **Privacy:** WAF logs can contain request details. Testing should use synthetic data, and log access, masking and retention need to be reviewed. The proposed retention is 30 days; I did not record an independent retention verification here.

R-01 and R-09 have been mitigated for the tested request patterns, but their residual likelihood and impact must still be reassessed against the original BoK risk matrix. I do not consider the residual risk to be zero.

## 10. Learning reflection and implementation time

**LO3 — Security Specialist:** Through this implementation I learned the difference between filtering at the network layer and inspecting at the application layer. The NSG and Cilium policies I implemented before control which connections are allowed, while the WAF analyzes HTTP requests. I also learned how TLS termination works, how AGIC interacts with the gateway, and how managed rules use anomaly scoring. The most useful evidence for me was comparing Detection with Prevention and confirming the reason for the HTTP 403 in the firewall logs.

**LO4 — Professional standard:** I selected a solution based on my original security design, existing infrastructure and the Azure for Students limitations. When the custom rate-limit configuration failed, I adjusted the scope instead of replacing the environment for an additional feature. I used the same markers and a benign control to evaluate the WAF and correlated the results with the logs. This helped me distinguish a functional deployment from a validated security control. I also identified the limitations of a lab certificate, the cost of operating the gateway and the tests that still need to be completed.

| Activity | Actual time |
|---|---:|
| Research, design, implementation and troubleshooting (combined) | 6 hours |
| **Total** | **6 hours** |

I recorded six hours in total. I did not measure the individual activities separately, so I do not assign an estimated breakdown as actual time.

## 11. Official references

- Microsoft Cloud Security Benchmark v2 — NS-6: https://learn.microsoft.com/en-us/security/benchmark/azure/mcsb-v2-network-security#ns-6-deploy-web-application-firewall
- Microsoft — Application Gateway infrastructure configuration: https://learn.microsoft.com/en-us/azure/application-gateway/configuration-infrastructure
- Microsoft — AGIC overview: https://learn.microsoft.com/en-us/azure/application-gateway/ingress-controller-overview
- Microsoft — Existing AKS and Application Gateway: https://learn.microsoft.com/en-us/azure/application-gateway/tutorial-ingress-controller-add-on-existing
- Microsoft — AGIC annotations: https://learn.microsoft.com/en-us/azure/application-gateway/ingress-controller-annotations
- Microsoft — TLS ingress: https://learn.microsoft.com/en-us/azure/application-gateway/ingress-controller-expose-service-over-http-https
- Microsoft — WAF rule sets: https://learn.microsoft.com/en-us/azure/web-application-firewall/ag/application-gateway-crs-rulegroups-rules
- Microsoft — Secure Application Gateway: https://learn.microsoft.com/en-us/azure/application-gateway/secure-application-gateway
- Microsoft — Rate limiting: https://learn.microsoft.com/en-us/azure/web-application-firewall/ag/rate-limiting-overview
- Microsoft — WAF logs: https://learn.microsoft.com/en-us/azure/web-application-firewall/ag/web-application-firewall-logs
- Microsoft — Application Gateway pricing: https://learn.microsoft.com/en-us/azure/application-gateway/understanding-pricing
- Microsoft — Start/stop and billing: https://learn.microsoft.com/en-us/azure/application-gateway/application-gateway-faq
- Kubernetes — Ingress NGINX retirement: https://kubernetes.io/blog/2026/01/29/ingress-nginx-statement/
- Terraform AzureRM — Application Gateway: https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/application_gateway
- Terraform AzureRM — WAF policy: https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/web_application_firewall_policy
- Repository: https://github.com/varfmx21/azure-iac
