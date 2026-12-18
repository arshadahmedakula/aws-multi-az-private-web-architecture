# Highly Available Multi-AZ AWS Web Architecture (VPC, ALB, ASG, Bastion & SSM)

![AWS](https://img.shields.io/badge/AWS-ap--south--1-FF9900?style=for-the-badge&logo=amazonaws&logoColor=white)
![Ubuntu](https://img.shields.io/badge/Ubuntu-26.04%20LTS-E95420?style=for-the-badge&logo=ubuntu&logoColor=white)
![Nginx](https://img.shields.io/badge/Nginx-Port%208080-009639?style=for-the-badge&logo=nginx&logoColor=white)
![Security](https://img.shields.io/badge/Security-IMDSv2%20%7C%20SG%20Chaining-blue?style=for-the-badge)

A production-style, Multi-AZ web application infrastructure built on AWS (`ap-south-1`). This project demonstrates network isolation, Security Group chaining, high availability across Availability Zones, and a side-by-side comparison of **Bastion Host SSH ProxyJump** vs. **keyless AWS Systems Manager (SSM) Session Manager** for administering private compute instances.

## Table of Contents
- [Architecture Diagram](#architecture-diagram)
- [Infrastructure Inventory](#infrastructure-inventory)
- [Defense-in-Depth Security Model](#defense-in-depth-security-model)
- [Implementation & Private Access Patterns](#implementation--private-access-patterns)
- [Real-World Troubleshooting Log (SSM Agent)](#real-world-troubleshooting-log-ssm-agent)
- [End-to-End Load Balancing Verification](#end-to-end-load-balancing-verification)
- [Architectural Tradeoffs & Production Roadmap](#architectural-tradeoffs--production-roadmap)
- [Cleanup & Cost Control](#cleanup--cost-control)

---

## Architecture Diagram

```mermaid
flowchart TB
    User([Internet Users]) -->|HTTP :80| IGW[Internet Gateway<br/>cloudops-lab-vpc-igw]
    Admin([Admin Workstation<br/>Restricted /32 IP]) -.->|SSH :22| IGW

    subgraph VPC["AWS VPC: cloudops-lab-vpc-vpc (10.0.0.0/16) | Region: ap-south-1"]
        subgraph PUB["Public Subnets (Route: 0.0.0.0/0 -> IGW)"]
            subgraph AZ1_PUB["ap-south-1a (10.0.0.0/20)"]
                ALB_1A["ALB Node<br/>cloudops-lab-alb<br/>(SG: cloudops-lab-alb-sg)"]
                Bastion["Bastion Host (t3.micro)<br/>Ubuntu 26.04 | IMDSv2<br/>(SG: cloudops-lab-bastion-sg)"]
                NAT[NAT Gateway<br/>cloudops-lab-nat-1a]
            end
            subgraph AZ2_PUB["ap-south-1b (10.0.16.0/20)"]
                ALB_1B["ALB Node<br/>cloudops-lab-alb<br/>(SG: cloudops-lab-alb-sg)"]
            end
        end

        subgraph PRIV["Private Subnets (Route: 0.0.0.0/0 -> NAT GW)"]
            subgraph ASG["Auto Scaling Group: cloudops-lab-asg (Min: 2 | Desired: 2 | Max: 4)"]
                subgraph AZ1_PRIV["ap-south-1a (10.0.128.0/20)"]
                    EC2_1A["Private App EC2 (t3.micro)<br/>Nginx on HTTP :8080 | IMDSv2<br/>Admin: Bastion ProxyJump<br/>(SG: cloudops-lab-app-sg)"]
                end
                subgraph AZ2_PRIV["ap-south-1b (10.0.144.0/20)"]
                    EC2_1B["Private App EC2 (t3.micro)<br/>Nginx on HTTP :8080 | IMDSv2<br/>Admin: SSM Session Manager<br/>IAM: cloudops-lab-ssm-role<br/>(SG: cloudops-lab-app-sg)"]
                end
            end
        end
    end

    SSM([AWS Systems Manager<br/>Session Manager])

    IGW -->|HTTP :80| ALB_1A
    IGW -->|HTTP :80| ALB_1B
    IGW -.->|SSH :22| Bastion

    ALB_1A -->|TG: cloudops-lab-tg<br/>HTTP :8080| EC2_1A
    ALB_1A -->|Cross-AZ HTTP :8080| EC2_1B
    ALB_1B -->|TG: cloudops-lab-tg<br/>HTTP :8080| EC2_1B
    ALB_1B -->|Cross-AZ HTTP :8080| EC2_1A

    Bastion -.->|SSH :22 via SG Chaining| EC2_1A
    Bastion -.->|SSH :22 via SG Chaining| EC2_1B

    EC2_1A -.->|Outbound Egress| NAT
    EC2_1B -.->|Outbound Egress & SSM| NAT
    NAT -.->|Egress via EIP| IGW
    EC2_1B -.->|AmazonSSMManagedInstanceCore| SSM
```

---

## Infrastructure Inventory

| Layer | Resource Name | Configuration |
| :--- | :--- | :--- |
| **VPC** | `cloudops-lab-vpc-vpc` | CIDR `10.0.0.0/16` in `ap-south-1` (Mumbai) |
| **Public Subnets** | `public1-ap-south-1a` / `public2-ap-south-1b` | `10.0.0.0/20` (AZ 1a) and `10.0.16.0/20` (AZ 1b) |
| **Private Subnets** | `private1-ap-south-1a` / `private2-ap-south-1b` | `10.0.128.0/20` (AZ 1a) and `10.0.144.0/20` (AZ 1b) |
| **Internet Gateway** | `cloudops-lab-vpc-igw` | Attached to VPC; `0.0.0.0/0` target for `rtb-public` |
| **NAT Gateway** | `cloudops-lab-nat-1a` | Deployed in `public1-ap-south-1a` with Elastic IP; `0.0.0.0/0` target for both private route tables |
| **Load Balancer** | `cloudops-lab-alb` | Internet-facing ALB across both public subnets; Listener `HTTP:80` -> `cloudops-lab-tg` |
| **Target Group** | `cloudops-lab-tg` | Instance target type, `HTTP:8080`, 2/2 healthy targets across both AZs, stickiness off |
| **Auto Scaling Group** | `cloudops-lab-asg` | Launch Template `cloudOps_template` (`t3.micro`, Ubuntu 26.04 LTS); Min `2`, Desired `2`, Max `4` |
| **Bastion Host** | `bastion host` | `t3.micro` in `public1-ap-south-1a`, IMDSv2 required |
| **IAM Role** | `cloudops-lab-ssm-role` | Instance profile with `AmazonSSMManagedInstanceCore` attached for keyless SSM access |

---

## Defense-in-Depth Security Model

### Security Group Chaining
Instead of opening CIDR ranges internally, each tier only accepts traffic from the specific Security Group in front of it:

| Security Group | Attached To | Inbound Protocol / Port | Allowed Source | Purpose |
| :--- | :--- | :--- | :--- | :--- |
| `cloudops-lab-alb-sg` | Application Load Balancer | `TCP 80 (HTTP)` | `0.0.0.0/0` | Public web ingress |
| `cloudops-lab-bastion-sg` | Bastion Host | `TCP 22 (SSH)` | `<ADMIN_IP>/32` | Locked-down admin SSH |
| `cloudops-lab-app-sg` | Private ASG Instances | `TCP 8080` | `cloudops-lab-alb-sg` | App traffic strictly from ALB |
| `cloudops-lab-app-sg` | Private ASG Instances | `TCP 22 (SSH)` | `cloudops-lab-bastion-sg` | Admin SSH strictly from Bastion |

![Application Security Group Rules](./assets/app-security-group.png)

### Additional Hardening
- **Zero Public Exposure on Compute:** Private EC2 instances have no public IPv4 addresses and no direct route to the Internet Gateway.
- **IMDSv2 Enforced:** Every EC2 instance requires session-oriented IMDSv2 tokens (`HttpTokens=required`) to mitigate SSRF metadata credential theft.

---

## Implementation & Private Access Patterns

### Pattern 1: Bastion Host with SSH ProxyJump (AZ 1a)
Rather than copying private `.pem` keys onto the Bastion Host, SSH agent forwarding and `ProxyJump` (`-J`) keep the private key strictly on the local workstation:

```bash
ssh-add --apple-use-keychain ~/path/to/bastion-key.pem
ssh -A -i ~/path/to/bastion-key.pem -J ubuntu@<BASTION_PUBLIC_IP> ubuntu@<PRIVATE_EC2_IP>
```

### Pattern 2: Keyless Administration via AWS SSM Session Manager (AZ 1b)
To eliminate SSH key management and inbound port `22` exposure, `cloudops-lab-ssm-role` (`AmazonSSMManagedInstanceCore`) was attached to the AZ 1b instance, enabling browser/CLI sessions directly over outbound HTTPS through the NAT Gateway.

![SSM Session Manager Proof](./assets/ssm-session-proof.png)

### Application Provisioning (Nginx on Port 8080)
Both private nodes were configured with Nginx listening on port `8080` (matching `cloudops-lab-tg`) with distinct payloads to verify cross-AZ load balancing. A reusable automation script is included in [`scripts/setup-nginx-8080.sh`](./scripts/setup-nginx-8080.sh).

---

## Real-World Troubleshooting Log (SSM Agent)

While enabling **AWS SSM Session Manager** on the private Ubuntu 26.04 instance (`ap-south-1b`), the node initially failed to appear in Fleet Manager.

**Root Cause Analysis & Resolution:**
1. **Snap vs. Systemd Service Discovery:** Running `systemctl status amazon-ssm-agent` returned `Unit amazon-ssm-agent.service could not be found`. On modern Ubuntu AMIs, the SSM agent runs as a Snap service (`sudo snap services amazon-ssm-agent`).
2. **NAT Egress Reachability Verification:** Confirmed outbound HTTPS connectivity to regional SSM endpoints through the NAT Gateway:
   ```bash
   curl -I https://ssm.ap-south-1.amazonaws.com
   curl -I https://ssmmessages.ap-south-1.amazonaws.com
   ```
3. **IAM Metadata & Backoff Diagnosis:** Inspecting `sudo snap logs amazon-ssm-agent -n 50` revealed `EC2RoleRequestError: no EC2 instance role found` (HTTP 404 from IMDS) followed by `[CredentialRefresher] Sleeping for 28m14s before retrying retrieve credentials`.
4. **IMDSv2 Verification & Fix:** After attaching `cloudops-lab-ssm-role`, verified STS credential delivery via IMDSv2:
   ```bash
   TOKEN=$(curl -sX PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 21600")
   curl -s -H "X-aws-ec2-metadata-token: $TOKEN" http://169.254.169.254/latest/meta-data/iam/security-credentials/
   ```
   Restarting the snap service (`sudo snap restart amazon-ssm-agent`) bypassed the 28-minute backoff, logging `Successfully connected with instance profile role credentials` and immediately bringing the node online in Session Manager.

---

## End-to-End Load Balancing Verification

Target Group `cloudops-lab-tg` confirmed **2/2 healthy targets** on `HTTP:8080` across `ap-south-1a` and `ap-south-1b`:

![Healthy Target Group](./assets/target-group-healthy.png)

Refreshing the ALB DNS (`http://cloudops-lab-alb-<id>.ap-south-1.elb.amazonaws.com`) alternates cleanly between both isolated private nodes:

| AZ 1a Response (Bastion-Managed Node) | AZ 1b Response (SSM-Managed Node) |
| :---: | :---: |
| ![AZ 1a Response](./assets/alb-response-az1a.png) | ![AZ 1b Response](./assets/alb-response-az1b.png) |

---

## Architectural Tradeoffs & Production Roadmap

- **Single NAT Gateway (Cost vs. Resilience):** Both private subnets share one NAT Gateway in `ap-south-1a` to keep lab costs low. In production, deploying one NAT Gateway per AZ removes the single point of failure for private egress and avoids cross-AZ data transfer charges.
- **Launch Template IAM & User Data Alignment:** Embed `cloudops-lab-ssm-role` and `scripts/setup-nginx-8080.sh` into a new Launch Template version and run an ASG **Instance Refresh** so every scaled-out instance boots pre-configured and SSM-ready—allowing the Bastion Host to be decommissioned.
- **HTTPS / TLS Termination:** Add an ACM SSL certificate and `HTTPS:443` listener on `cloudops-lab-alb` with automatic `HTTP:80` -> `HTTPS:443` redirection.
- **Infrastructure as Code (IaC):** Codify the entire stack in Terraform for repeatable multi-environment deployments.

---

## Cleanup & Cost Control

To avoid ongoing hourly charges after testing, tear down resources in this order:
1. Delete the **Auto Scaling Group** (terminates private EC2 instances) and terminate the **Bastion Host**.
2. Delete the **Application Load Balancer** and **Target Group**.
3. Delete the **NAT Gateway** and release its **Elastic IP**.
4. Delete the **VPC** (removes subnets, route tables, IGW, and non-default security groups).
