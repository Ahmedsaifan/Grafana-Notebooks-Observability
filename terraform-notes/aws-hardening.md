# AWS hardening reference

Design notes for the infrastructure under the Kubernetes layer. This is reference material, not an applied Terraform module. Names and CIDRs are illustrative.

## 1. Security groups: zero `0.0.0.0/0` inbound

| Security group | Inbound | Outbound |
|---|---|---|
| EKS node SG | Self; EKS cluster SG (kubelet/API) | VPC CIDR on 443 (endpoints), S3 prefix list on 443, self |
| VPC endpoint SG | 443 from the node SG and the SSM host SG only | None needed |
| SSM host SG (operator jump host, optional) | **None.** Session Manager is outbound-only | VPC CIDR on 443 |
| EKS cluster SG | 443 from the node SG and the SSM host SG | Default |

Rules of thumb:

- No rule with `0.0.0.0/0` or `::/0` as a source, and no `0.0.0.0/0` egress either, because there is no NAT or internet route to use it.
- No port 22. Shell access is Session Manager only.
- Reference security groups instead of CIDRs wherever possible.
- EKS cluster endpoint: private access on, **public access off**.

Verification (should return nothing):

```bash
aws ec2 describe-security-groups \
  --filters Name=ip-permission.cidr,Values=0.0.0.0/0 \
  --query 'SecurityGroups[].[GroupId,GroupName]' --output text
```

## 2. VPC endpoints (no NAT, no internet gateway route)

| Endpoint | Type | Why it is needed |
|---|---|---|
| `s3` | Gateway (free) | ECR image layers are served from S3 |
| `ecr.api`, `ecr.dkr` | Interface | Image pulls from private ECR |
| `sts` | Interface | IRSA token exchange |
| `ec2` | Interface | EBS CSI driver API calls |
| `kms` | Interface | Encrypt/decrypt and grants for EBS and secrets |
| `ssm`, `ssmmessages`, `ec2messages` | Interface | Session Manager on nodes or jump host |
| `eks` | Interface | `eks:DescribeCluster` from the jump host (for `aws eks update-kubeconfig`) |
| `eks-auth` | Interface | Only if you use EKS Pod Identity |
| `logs` | Interface | Optional: control-plane and session logs |

Hardening:

- Enable **private DNS** on every interface endpoint so SDKs resolve to it without configuration.
- Attach **endpoint policies** that restrict calls to your own account (for example `aws:PrincipalAccount`).
- If you restrict the S3 gateway endpoint policy, it must still allow the AWS-managed ECR layer bucket for your region (`prod-<region>-starport-layer-bucket`), or image pulls fail.
- Interface endpoints bill per endpoint per AZ plus data processed. For the demo profile use one AZ and drop optional endpoints (`logs`, `eks-auth`).

## 3. KMS and EBS encryption

- One **customer-managed key** with automatic rotation enabled.
- Turn on **EBS encryption by default** for the account and region, pointed at that key, so a mistake cannot create an unencrypted volume.
- The `gp3-kms` StorageClass sets `encrypted: "true"` and `kmsKeyId`, so Prometheus and Grafana volumes (and their snapshots) use the same key.
- Enable EKS **secrets envelope encryption** (`encryption_config`) with the same or a dedicated key.
- Key policy: allow the EBS CSI driver role the minimum it needs on the key.

```json
{
  "Sid": "AllowEbsCsiDriver",
  "Effect": "Allow",
  "Principal": { "AWS": "arn:aws:iam::ACCOUNT_ID:role/ebs-csi-driver" },
  "Action": [
    "kms:Encrypt", "kms:Decrypt", "kms:ReEncrypt*",
    "kms:GenerateDataKey*", "kms:DescribeKey", "kms:CreateGrant"
  ],
  "Resource": "*"
}
```

`kms:CreateGrant` can be further constrained with the condition `kms:GrantIsForAWSResource = true`.

## 4. Least-privilege workload identity (IRSA or Pod Identity)

- **Prometheus, Grafana and kube-state-metrics need no AWS permissions.** Their ServiceAccounts carry no IAM role, and the first two do not even mount a token.
- Only the **EBS CSI controller** gets an IAM role: AWS's managed `AmazonEBSCSIDriverPolicy` plus the KMS statement above.
- IRSA trust policy: trust the cluster OIDC provider and pin **both** `:aud = sts.amazonaws.com` and `:sub = system:serviceaccount:kube-system:ebs-csi-controller-sa`.
- Pod Identity alternative: trust `pods.eks.amazonaws.com` and create a pod identity association for the same ServiceAccount (requires the `eks-auth` endpoint).
- **Block pods from using the node role:** require IMDSv2 and set the metadata hop limit to `1` on the node launch template, so pod containers cannot reach the instance credentials.

## 5. Operator access

- IAM policy for humans: `ssm:StartSession` limited by resource tag to the jump host, plus `eks:DescribeCluster`.
- Enable Session Manager logging to a KMS-encrypted S3 bucket or CloudWatch log group.
- Pattern for reaching Grafana from a laptop: on the SSM host run `kubectl -n monitoring port-forward svc/grafana 3000:3000`, then from the laptop open a tunnel with `aws ssm start-session --target <instance-id> --document-name AWS-StartPortForwardingSession --parameters portNumber=3000,localPortNumber=3000`.
- Grant Kubernetes RBAC for `pods/portforward` only to the operators who need it.

## 6. Cost notes

- No NAT Gateway, no ALB/NLB, no public IPv4 addresses.
- Tag everything with `owner` and `ttl` so the teardown workflow can find it.
- Before teardown completes, confirm nothing billable remains: EBS volumes and snapshots, interface endpoints, ENIs, CloudWatch log groups.

## 7. Pre-deploy checklist

- [ ] No security group rule allows `0.0.0.0/0` inbound (command in section 1 returns nothing)
- [ ] EKS public endpoint disabled
- [ ] All endpoints in section 2 exist with private DNS on
- [ ] EBS encryption by default enabled; StorageClass `kmsKeyId` points to your CMK
- [ ] IMDSv2 required, hop limit 1
- [ ] Only the EBS CSI controller has an IAM role
- [ ] Images mirrored to ECR and pinned by digest
