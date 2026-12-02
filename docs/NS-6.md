# NS-6 — Deploy web application firewall

**Project:** ForgeTask — Security Engineering (Yellow Team), Fontys AV-CSP  
**Benchmark:** Microsoft Cloud Security Benchmark v2 (preview)  
**Related BoK risks:** R-01 and R-09 (web application threats)  
**Status:** Design selected; implementation and validation pending  
**Implementation branch:** `security/ns-6` (proposed)  
**Actual time spent:** Pending (research, implementation and troubleshooting; record actual time)

## 1. Problem

After implementing NS-2 and NS-1, PostgreSQL and Key Vault are protected by private connectivity and the application pods have restricted network flows. However, the public entry point of ForgeTask is still an ingress-nginx controller behind an Azure Load Balancer. Its existing ingress configuration exposes `/` and `/api` over HTTP. There is no WAF policy in front of those routes.

An NSG and a Kubernetes NetworkPolicy can restrict network connections, but they cannot distinguish a legitimate HTTP request from one containing a SQL injection or XSS pattern. My objective is to inspect requests before they reach the frontend or backend, protect credentials in transit from the client, and remove the previous public ingress path so the WAF cannot be bypassed through it.

## 2. Decision

| Alternative | Trade-off | Decision |
|---|---|---|
| Keep ingress-nginx and add another proxy | Fewer initial changes, but retains a retired ingress component and a potential bypass path | Not selected |
| Azure Front Door Premium with WAF | Managed WAF and global edge delivery; additional origin-protection design and recurring cost | Not selected for this regional lab |
| Application Gateway for Containers with WAF | Kubernetes-native alternative; requires a different integration and regional/cost review | Deferred |
| Azure Application Gateway WAF_v2 with AGIC | Managed regional WAF, direct routing to AKS pods, existing VNet and CNI can be reused; recurring gateway cost | Selected, subject to quota and deployment validation |

I selected Application Gateway WAF_v2 because it fits the architecture from my BoK and the existing VNet in Denmark East. AGIC (Application Gateway Ingress Controller) can configure the gateway from Kubernetes Ingress resources, instead of using fixed backend pod IP addresses that can change after a deployment. This also allows me to retire ingress-nginx, which the Kubernetes project retired in March 2026.

For the lab I will use a small autoscaling range and stop the gateway outside testing sessions. A minimum instance count of zero does not eliminate its fixed hourly cost. I will check the current regional price and remaining Azure for Students credits before deployment. No additional Microsoft Entra directory is required; AGIC uses an Azure managed identity, subject to the permissions available in the Fontys subscription.

## 3. MCSB v2 mapping

| Requirement | Selected implementation | Status |
|---|---|---|
| NS-6.1 — Select an Azure WAF service | Application Gateway WAF_v2 | Pending |
| NS-6.1 — Configure appropriate rules | Microsoft DRS 2.2 and a login rate-limit custom rule | Pending |
| NS-6.1 — Configure policy mode | Detection for tuning, then Prevention | Pending |
| NS-6.1 — Associate policy with endpoint | Gateway-wide WAF policy and removal of the old public ingress | Pending |
| Complementary protection | Client-side TLS, HTTP redirect and preserved NS-1/NS-2 controls | Pending |
| Complementary monitoring | WAF and access logs in Log Analytics | Pending |

DRS 2.2 is selected as a current Microsoft-managed rule set. The initial custom rate threshold is a lab design decision, not a measured production limit. Bot Manager rules, broader DDoS protection and advanced tuning are deferred unless the tests or risk assessment indicate a need.

## 4. Target Design
![architecture diagram](image-41.png)

The gateway requires its own subnet. I selected `10.10.3.0/24` because it does not overlap the existing AKS and private endpoint subnets and matches Microsoft's recommended sizing for Application Gateway v2. The gateway is a Layer 7 reverse proxy, not a Private Endpoint. The two PaaS resources remain protected by the NSG created during NS-1.

| Source | Destination | Protocol / port | Target action |
|---|---|---|---|
| Client | Application Gateway | HTTPS 443 | Inspect and allow legitimate requests |
| Client | Application Gateway | HTTP 80 | Redirect to HTTPS; no credentials over HTTP |
| Application Gateway subnet | Frontend | HTTP 3000 | Allow through NetworkPolicy |
| Application Gateway subnet | Backend | HTTP 8080 | Allow through NetworkPolicy |
| Frontend | Backend | HTTP 8080 | Preserve NS-1 allow rule |
| Backend | PostgreSQL PE | TCP 5432 | Preserve NS-1/NS-2 allow rule |
| Node-side CSI provider | Key Vault PE | HTTPS 443 | Preserve existing path and identity |
| Internet | Old NGINX endpoint / direct application service | Any | Remove public bypass |
| Application Gateway subnet | Private endpoint subnet | TCP 5432 / 443 | Denied by existing PE NSG |

TLS terminates at the gateway so the WAF can inspect the HTTP request. The internal gateway-to-pod connections remain HTTP for this iteration; end-to-end TLS is not claimed. A short-lived lab certificate trusted explicitly by the testing client is acceptable for controlled tests only. A publicly trusted certificate and a renewal procedure are necessary for normal external users.

## 5. Validation Plan

| ID | Test | Expected outcome | Actual / evidence |
|---|---|---|---|
| NS6-T01 | Baseline: inspect ingress, services and old public entry | Existing HTTP route; no WAF in the baseline | Pending |
| NS6-T02 | Gateway provisioning, WAF association, AGIC and backend health | Gateway succeeded; both backend pools healthy; policy enabled | Pending |
| NS6-T03 | Client TLS, HTTP redirect and routing | Certificate/hostname verified; redirect to HTTPS; legitimate frontend and API flows | Pending |
| NS6-T04 | Detection mode with harmless SQLi/XSS marker requests | Rule matches visible in firewall logs; no WAF block in Detection | Pending |
| NS6-T05 | Prevention mode with same marker requests and a benign control | Malicious patterns blocked and correlated to WAF logs; benign request allowed | Pending |
| NS6-T06 | Login rate-limit custom rule | Excess controlled test requests blocked and matching custom rule logged | Pending |
| NS6-T07 | Bypass test | Old public IP no longer serves ForgeTask; no alternative public application LoadBalancer/NodePort | Pending |
| NS6-T09 | IaC and deployment workflow | No unexpected drift; deployment does not recreate NGINX; HTTPS route preserved | Pending |

## 6. Implementation and evidence

### 6.1 AS-IS analysis

I will record the original public ingress IP, ingress class, application services and current NetworkPolicies before changing the infrastructure. I will use this as a reference to verify that the previous public route is removed after the migration.

Evidence: ![baseline screenshot](image-31.png)

with this we can see we have a "ingress-nginx-controller" with the external ip "9.205.172.118".  we have our 4 policies in the kubernetes with cilium and the helm resources installed, a ingress-nginx without protection with WAF. 

In this baseline only we have the Azure Load Balancer.


### 6.2 Application Gateway and WAF policy

The planned Terraform file is `terraform/web-application-firewall.tf`. It defines a dedicated subnet, a Standard static public IP with DNS label, a WAF policy, Application Gateway WAF_v2, a Log Analytics workspace and diagnostic settings. The gateway is initially created with an empty backend pool; AGIC will later manage the application routing.

The WAF policy starts in Detection mode to identify possible false positives. I will enable Prevention in the committed Terraform configuration after validating normal traffic and test rule matches. This keeps the final security setting reproducible.

Evidence: ![error for ratelimirrule not supported in denmark east in terraform apply](image-32.png)

one error i found was the region i am using to deploy the WAF, not support the ratelimit rule is not supported in this region "Denmark East", so the rule that i put to rate limit the /auth path in the SaaS is commented and maybe i can apply in the SaaS code or inside of the ingress "nginx.ingress.kubernetes.io/limit-rps".

re running the apply, we can create the missings resources and we can ensure this with this output
![running waf using application-gateway command](image-33.png)

### 6.3 AKS integration and segmentation

AGIC will be enabled through the existing AKS Terraform resource. The gateway configuration and the WAF policy are managed by Terraform, while AGIC manages routing, backend pools, listeners, probes and Ingress certificates. I will review the lifecycle exclusions and Terraform plan to avoid overwriting the configuration reconciled by AGIC.

![agic installed and running](image-34.png)

The existing Cilium policies need an ingress allowance from the gateway subnet on the correct application ports. I will retain the old ingress allowance only during the controlled transition and remove it after the new route works. The application's Services remain ClusterIP; the old public ingress and its Helm installation will be removed from both the running environment and deployment workflow.

Evidence: [insert AKS add-on, NetworkPolicy and backend health results].

### 6.4 TLS and application routing

The planned ingress is `k8s/ingress.yaml` using the AGIC annotation, the gateway hostname, the TLS secret and HTTP-to-HTTPS redirection. The frontend and API paths are preserved, and AGIC should infer health probes from the existing deployments (`/` for the frontend and `/health` for the backend). I will verify the actual probe configuration and backend health instead of assuming it works.

Certificate keys will not be committed to Git. If I use a lab CA, I will verify the hostname and trust chain with an explicitly trusted CA certificate. This does not provide public CA trust. Record the actual certificate method, validity and renewal limitation here.

Evidence: [insert TLS, redirect, routing and healthy backend screenshots].

## 7. Security testing

### NS6-T04 — Detection mode

I will send a harmless SQLi marker and an XSS marker to a non-mutating test URL in my own application. I will use the same markers during Prevention mode and record the time, status code, request URI and WAF rule/action. A successful response in Detection mode does not imply the application is vulnerable; the WAF is deliberately not blocking rule matches.

![sending requests to app](image-36.png)

![azure logs in portal](image-37.png)

we can see the detection from the rules owasp and matched in detection mode

### NS6-T05 — Prevention mode

After reviewing the Detection logs, I will change the policy to Prevention through Terraform and repeat the same requests, including a benign control. A 403 alone is not proof of WAF enforcement; I will correlate the request with a blocking event in `AGWFirewallLogs`. If a marker does not trigger a rule, I will record it rather than claim a successful block.

![commands execution](image-39.png)
first one is xss, second is sql and the third is normal

![logs with prevention mode](image-38.png)

Test Scenario	Traffic Type	WAF Mode	Request / Payload (RequestUri)	HTTP Status	Log Timestamp (UTC)	Log Action	Rule ID(s)	WAF Rule Message & Anomaly Score	Transaction ID
Baseline (Legitimate Access)
	Legitimate	Prevention	GET / (No payload)	307 (Allowed)	N/A	Not in FirewallLogs	None	Clean traffic forwarded to AKS frontend (redirected to /login). Logged only in AGWAccessLogs.	N/A
SQL Injection Probe (Baseline Run)
	Malicious (SQLi)	Detection	GET /?ns6probe=1%27+OR+%271%27%3D%271	(Allowed in Detection)	12/2/2026, 10:11:31 PM	Matched → Detected	942100 → 949110	SQL Injection Attack Detected via libinjection (Total Score: 5); logged for visibility without blocking.	362da4b5d0c98d29fd103743b0641f8c
XSS Attack Probe (Enforcement)
	Malicious (XSS)	Prevention	GET /?ns6probe=%3Cscript%3Ealert%281%29%3C%2Fscript%3E	403 (Blocked)	12/2/2026, 10:31:45 PM	Matched (x3) → Blocked	941100, 941110, 941160 → 949110	Three XSS rules matched (libinjection, Script Tag Vector, HTML Injection), accumulating Total Score: 15 → Blocked by rule 949110.	5149a836f6de0976855dfa62556b7163
SQL Injection Probe (Enforcement)
	Malicious (SQLi)	Prevention	GET /?ns6probe=1%27+OR+%271%27%3D%271	403 (Blocked)	12/2/2026, 10:32:14 PM	Matched → Blocked	942100 → 949110	SQL Injection Attack Detected via libinjection (Total Score: 5) → Blocked at the edge by rule 949110.	d9a0f8179955ee53ae308adbc141299d


### NS6-T06 — Login rate limiting

Because of the restriction of the Denmark East not pplaied this test, this is planned for furutre implementations and others things

### NS6-T07 — WAF bypass

Once the new route works, I will remove the old ingress-nginx deployment and public LoadBalancer service. I will repeat an external request to the previously recorded public IP and inspect all public application services and ingress objects. A failed request alone is not sufficient; I will also verify that the old application route was removed. The AKS outbound public IP and administrative API endpoint are separate concerns and will not be removed blindly.

![old ip not function and new one works](image-40.png)
we can see the first row is our WAF,

### NS6-T09 — Reproducibility

I will update `deploy-app.yml` to stop installing ingress-nginx, apply the new Ingress and policies, check that the TLS secret exists and report the HTTPS hostname. The private key remains outside Git; a fresh cluster requires an authorized certificate provisioning procedure. I will run the deployment workflow and inspect a new Terraform plan for unexpected changes after AGIC reconciliation.

Evidence: [insert workflow run link, Terraform plan and post-deployment checks].

## 8. Validation summary

| Test | Result | Evidence |
|---|---|---|
| NS6-T01 | Pending | — |
| NS6-T02 | Pending | — |
"az network application-gateway waf-policy show \
  -g "$RG" \
  -n "$WAF" \
  --query '{
    Mode:policySettings.mode,
    State:policySettings.state,
    Rules:managedRules.managedRuleSets
  }' \
  -o json
{
  "Mode": "Detection",
  "Rules": [
    {
      "computedDisabledRules": [
        {
          "ruleGroupName": "RFI",
          "rules": [
            931100,
            931130
          ]
        },
        {
          "ruleGroupName": "PHP",
          "rules": [
            933151
          ]
        },
        {
          "ruleGroupName": "XSS",
          "rules": [
            941101,
            941120,
            941150,
            941320,
            941330,
            941340,
            941380
          ]
        },
        {
          "ruleGroupName": "SQLI",
          "rules": [
            942110,
            942120,
            942150,
            942180,
            942200,
            942210,
            942260,
            942300,
            942310,
            942330,
            942340,
            942361,
            942370,
            942380,
            942390,
            942400,
            942410,
            942430,
            942440,
            942450,
            942470,
            942480,
            942510
          ]
        },
        {
          "ruleGroupName": "JAVA",
          "rules": [
            944200,
            944210,
            944240,
            944250
          ]
        },
        {
          "ruleGroupName": "PROTOCOL-ATTACK",
          "rules": [
            921151,
            921422
          ]
        },
        {
          "ruleGroupName": "PROTOCOL-ENFORCEMENT",
          "rules": [
            920121,
            920200,
            920201,
            920230,
            920271,
            920300,
            920320,
            920341,
            920420
          ]
        },
        {
          "ruleGroupName": "MS-ThreatIntel-WebShells",
          "rules": [
            99005002,
            99005003,
            99005004,
            99005005,
            99005006
          ]
        },
        {
          "ruleGroupName": "MS-ThreatIntel-AppSec",
          "rules": [
            99030001,
            99030002,
            99030003,
            99030004,
            99030005,
            99030006
          ]
        },
        {
          "ruleGroupName": "MS-ThreatIntel-CVEs",
          "rules": [
            99001001,
            99001002,
            99001003,
            99001004,
            99001005,
            99001006,
            99001007,
            99001008,
            99001009,
            99001010,
            99001011,
            99001012,
            99001013,
            99001014,
            99001015,
            99001016,
            99001017,
            99001019
          ]
        },
        {
          "ruleGroupName": "MS-ThreatIntel-SQLI",
          "rules": [
            99031001,
            99031002,
            99031003,
            99031004,
            99031005,
            99031006
          ]
        },
        {
          "ruleGroupName": "MS-ThreatIntel-XSS",
          "rules": [
            99032002
          ]
        }
      ],
      "ruleGroupOverrides": [],
      "ruleSetType": "Microsoft_DefaultRuleSet",
      "ruleSetVersion": "2.2"
    }
  ],
  "State": "Enabled"
}"
| NS6-T03 | Pending | — |
![https redirection](image-35.png)
"❯ curl --cacert "$TLS_DIR/ca.crt" \
  -v "https://$APP_HOST/" \
  -o /dev/null
* Host forgetask-waf-w9lsxv.denmarkeast.cloudapp.azure.com:443 was resolved.
* IPv6: (none)
* IPv4: 9.205.251.58
*   Trying 9.205.251.58:443...
* ALPN: curl offers h2,http/1.1
} [5 bytes data]
* TLSv1.3 (OUT), TLS handshake, Client hello (1):
} [1638 bytes data]
* SSL Trust Anchors:
*   CAfile: /home/varfmx21/.forgetask-ns6-tls/ca.crt
{ [5 bytes data]
* TLSv1.3 (IN), TLS handshake, Server hello (2):
{ [122 bytes data]
* TLSv1.3 (IN), TLS change cipher, Change cipher spec (1):
{ [1 bytes data]
* TLSv1.3 (IN), TLS handshake, Encrypted Extensions (8):
{ [25 bytes data]
* TLSv1.3 (IN), TLS handshake, Certificate (11):
{ [1005 bytes data]
* TLSv1.3 (IN), TLS handshake, CERT verify (15):
{ [264 bytes data]
* TLSv1.3 (IN), TLS handshake, Finished (20):
{ [52 bytes data]
* TLSv1.3 (OUT), TLS change cipher, Change cipher spec (1):
} [1 bytes data]
* TLSv1.3 (OUT), TLS handshake, Finished (20):
} [52 bytes data]
* SSL connection using TLSv1.3 / TLS_AES_256_GCM_SHA384 / x25519 / RSASSA-PSS
* ALPN: server accepted http/1.1
* Server certificate:
*   subject: CN=forgetask-waf-w9lsxv.denmarkeast.cloudapp.azure.com
*   start date: Dec  2 20:48:56 2026 GMT
*   expire date: Jan  1 20:48:56 2027 GMT
*   issuer: CN=ForgeTask Lab CA
*   Certificate level 0: Public key type RSA (2048/112 Bits/secBits), signed using sha256WithRSAEncryption
*   Certificate level 1: Public key type RSA (3072/128 Bits/secBits), signed using sha256WithRSAEncryption
*   subjectAltName: "forgetask-waf-w9lsxv.denmarkeast.cloudapp.azure.com" matches cert's "forgetask-waf-w9lsxv.denmarkeast.cloudapp.azure.com"
* OpenSSL verify result: 0
* SSL certificate verified via OpenSSL.
* Established connection to forgetask-waf-w9lsxv.denmarkeast.cloudapp.azure.com (9.205.251.58 port 443) from 192.168.4.141 port 44936 
  % Total    % Received % Xferd  Average Speed  Time    Time    Time   Current
                                 Dload  Upload  Total   Spent   Left   Speed
  0      0   0      0   0      0      0      0                              0* using HTTP/1.x
} [5 bytes data]
> GET / HTTP/1.1
> Host: forgetask-waf-w9lsxv.denmarkeast.cloudapp.azure.com
> User-Agent: curl/8.23.0
> Accept: */*
> 
* Request completely sent off
{ [5 bytes data]
* TLSv1.3 (IN), TLS handshake, Newsession Ticket (4):
{ [313 bytes data]
* TLSv1.3 (IN), TLS handshake, Newsession Ticket (4):
{ [313 bytes data]
< HTTP/1.1 307 Temporary Redirect
< Date: Wed, 02 Dec 2026 22:09:40 GMT
< Transfer-Encoding: chunked
< Connection: keep-alive
< location: /login
< 
{ [16 bytes data]
100      6   0      6   0      0     67      0                              0
* Connection #0 to host forgetask-waf-w9lsxv.denmarkeast.cloudapp.azure.com:443 left intact"
| NS6-T04 | Pending | — |
| NS6-T05 | Pending | — |
| NS6-T06 | Pending | — |
| NS6-T07 | Pending | — |
| NS6-T09 | Pending | — |

## 9. Residual risks and operational considerations

- A WAF reduces exposure to known request patterns but does not fix vulnerabilities in ForgeTask, including broken authorization, insecure business logic or unpatched dependencies. It cannot guarantee that every malicious request is detected.
- Client-to-gateway TLS does not encrypt the internal HTTP hops. End-to-end TLS is deferred and must be considered before production use.
- A lab CA is not publicly trusted. Certificate expiry, renewal and private-key storage require a documented process. A production deployment needs a trusted certificate and managed renewal.
- Rate limiting is approximate and IP-based; shared NAT may cause false positives, while distributed attackers can use multiple source IPs. Login throttling and MFA remain complementary controls.
- The current scope does not include full DDoS protection, all system namespaces, or the AKS management API. The previous NS-1/NS-2 residual risks still apply.
- Gateway and logs generate costs. I will stop the gateway between authorized test sessions, verify its operational state and keep in mind that independent resources such as public IPs, DNS, storage and log ingestion may still incur charges. This reduces unnecessary cloud consumption but means the lab is not continuously available.
- WAF logs may include request details. I will use synthetic data, restrict log access, avoid publishing sensitive fields and configure masking/retention where needed. Log retention is initially 30 days.
- A gateway-only change is not proof of MCSB compliance. The residual likelihood and impact of the relevant BoK risks must be reassessed against the original matrix after testing.

## 10. Learning reflection and implementation time

**LO3 — Security Specialist:** I will explain how Layer 7 inspection differs from NSG filtering, how a reverse proxy terminates TLS, how AGIC discovers pod endpoints, how managed and custom WAF rules work, and why Detection mode and Prevention mode have different security effects. My evidence will include actual policy configuration, backend health, TLS validation and correlated WAF logs.

**LO4 — Professional standard:** I will justify the selected WAF against the alternatives and student subscription restrictions, explain why I staged the migration, demonstrate positive and negative tests with comparable inputs, distinguish WAF blocking from application errors, and document false positives, operational costs, privacy considerations and residual risks. I will revise this reflection using my own observations after the implementation.

| **Total** | **5**  jhours| |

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
