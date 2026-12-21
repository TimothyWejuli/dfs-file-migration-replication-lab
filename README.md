# DFS File Migration and Replication Lab

Moving a Finance file share from one Windows file server to another in Azure without changing anything on the users' side. The lab uses DFS Namespaces, DFS Replication, and robocopy, and the infrastructure is built with Terraform.

**Video walkthrough:** [Azure DFS File Server Migration with Terraform (Loom)](https://www.loom.com/share/825d5dea095d47428c991d88c22073df)

---

## The Business Problem This Lab Solves

Many organizations still map users' drives straight to a file server name, such as `\\FS01\Finance`. That works until the server has to be replaced, upgraded, or retired. Then every user's drive mapping is tied to the old server, so a migration means touching every desktop, scheduling downtime, and taking the risk that some users lose access to files they need for daily work.

For a team supporting business-critical file shares, the goals are:

- Move the data to a new server without users noticing.
- Keep permissions intact so the right people still have access, and no one else does.
- Prove the data on the new server matches the old one before switching users over.
- Keep the old server current so there is a way back if something goes wrong.

## How This Lab Solves It

| Business challenge | Solution in this lab | Proof |
|---|---|---|
| Users are tied to one server name | A domain-based DFS namespace, `\\lab.local\Files\Finance`, sits in front of the share, and the user's F: drive points at the namespace instead of the server | [DFS tab showing FS01 active](screenshots/03-dfs-tab-fs01-active.png) |
| A migration could damage permissions | The folder permissions were backed up with `icacls` before any change, and robocopy copied the data with its security | [ACL backup, 0 failures](screenshots/01-fs01-inventory-acl-backup.png), [Finance group access on FS02](screenshots/05-fs02-acl-and-share.png) |
| Large copies over the network are slow | FS02 was pre-seeded with robocopy before replication was turned on | [501 files, 200 MB, 0 failed](screenshots/04-robocopy-preseed-fs02.png) |
| Both servers need to stay in sync | DFS Replication group `RG-Finance`, with FS01 as the primary member | [File written on FS01 read back from FS02](screenshots/07-replication-test.png) |
| Switching servers shouldn't disrupt users | Cutover by taking the FS01 namespace target offline and leaving FS02 online | [DFS tab showing FS02 active, same F: drive](screenshots/08-dfs-tab-fs02-active.png) |
| The team needs evidence the migration is healthy | DFS Replication health report after the cutover | [0 errors, 0 warnings](screenshots/09-dfsr-health-report.png) |

---

## Architecture

![Architecture diagram](screenshots/00-architecture.png)

| Component | Details |
|---|---|
| Resource group | `rg-dfs-lab`, East US |
| Network | `vnet-dfs` (10.0.0.0/16), subnet `snet-servers` (10.0.1.0/24), DNS servers set to DC01 |
| Network security group | `nsg-dfs`, allowing RDP only from my public IP |
| DC01 (10.0.1.4) | Windows Server 2022. Active Directory Domain Services, DNS, DFS Namespace. The only VM with a public IP (`pip-dc01`) |
| FS01 (10.0.1.5) | Windows Server 2022. Original Finance file share |
| FS02 (10.0.1.6) | Windows Server 2022. New Finance file share |
| CLIENT01 (10.0.1.7) | Windows 11. Used to test as a domain user |
| Cost controls | Standard SSD disks and a nightly auto-shutdown at 10 PM Eastern on every VM |

The other three VMs have no public IPs. I reached them through Remote Desktop from inside DC01.

---

## Build Walkthrough

### 1. Deploy the infrastructure with Terraform

The [`terraform`](terraform/) folder builds the resource group, network, security group, DC01's public IP, the four VMs, and their shutdown schedules. Inputs are passed as environment variables, so the subscription ID, my IP and the admin password are never saved in a file:

```powershell
$env:TF_VAR_subscription_id = (az account show --query id -o tsv); $env:TF_VAR_my_ip = (Invoke-RestMethod https://api.ipify.org); $env:TF_VAR_admin_password = Read-Host "VM admin password"
terraform init; terraform plan -out tfplan; terraform apply tfplan
```

The VMs use `Standard_D2as_v4`. See [Troubleshooting](#troubleshooting) for why.

### 2. Build the domain

On DC01 I installed AD DS and DNS and created the `lab.local` forest. Then I created a `LabUsers` OU, a `GG-Finance-RW` security group, and two test users: `fin.user1`, a Finance group member, and `hr.user1`, not a member. FS01, FS02 and CLIENT01 were joined to the domain, and DFS Replication was installed on both file servers.

### 3. Build the original Finance share on FS01 and back up its permissions

I created `C:\Shares\Finance`, removed inherited permissions, and granted Modify to `GG-Finance-RW`, plus Full Control to Administrators and SYSTEM. Then I shared it as `Finance` and filled it with 500 sample reports in month folders, plus one 200 MB file.

Before any change, I took an inventory and saved a backup of the permissions:

```powershell
icacls "C:\Shares\Finance" /save C:\Reports\Finance_ACL_Backup.txt /t /c
```

![FS01 inventory and ACL backup](screenshots/01-fs01-inventory-acl-backup.png)

This shows 501 files totaling about 200 MB. The permission backup processed 508 items (the 501 files plus 7 folders) with 0 failures. That backup is the restore point if permissions are ever damaged.

### 4. Show the starting point: a drive mapped to a server name

Signed in to CLIENT01, I mapped F: straight to FS01, the way many environments do today:

```powershell
net use F: \\FS01\Finance /persistent:yes
```

![Drive mapped directly to FS01](screenshots/02-client-drive-mapped-to-fs01.png)

The files open, but the user now depends on the name FS01. This is the dependency the namespace removes.

### 5. Put a DFS namespace in front of FS01

On DC01 I created the domain namespace `\\lab.local\Files` and a `Finance` folder targeting `\\FS01\Finance`. I also lowered the referral cache time to 300 seconds, so clients check for changes sooner. Then I repointed the client's F: drive to the namespace path:

```powershell
New-DfsnRoot -Path "\\lab.local\Files" -TargetPath "\\DC01\Files" -Type DomainV2
New-DfsnFolder -Path "\\lab.local\Files\Finance" -TargetPath "\\FS01\Finance"; Set-DfsnFolder -Path "\\lab.local\Files\Finance" -TimeToLiveSec 300
net use F: /delete /y; net use F: \\lab.local\Files\Finance /persistent:yes
```

![DFS tab showing FS01 active](screenshots/03-dfs-tab-fs01-active.png)

The F: drive is now `Finance (\\lab.local\Files)`, and its DFS tab shows `\\FS01\Finance` as Active. The user's data didn't change, only the path they use to reach it.

### 6. Pre-seed FS02 with robocopy

On FS02 I copied the data from FS01 in backup mode, copying all file security and excluding DFS Replication's private folder:

```powershell
robocopy \\FS01\C$\Shares\Finance C:\Shares\Finance /E /B /COPYALL /R:6 /W:5 /MT:32 /XD DfsrPrivate /TEE /LOG:C:\Reports\robocopy_finance.log
```

![Robocopy summary](screenshots/04-robocopy-preseed-fs02.png)

All 7 folders and 501 files (200.01 MB) copied with 0 failures.

### 7. Validate permissions and capture file hashes

![FS02 permissions and share](screenshots/05-fs02-acl-and-share.png)

On FS02, `icacls` shows `LAB\GG-Finance-RW:(OI)(CI)(M)`, along with Administrators and SYSTEM, so the Finance permissions came across intact. The Finance share was created on FS02.

The `Get-DfsrFileHash` command in this screenshot failed because the DFS Replication tools were not yet installed on FS02 (see [Troubleshooting](#troubleshooting)).

![FS01 file hashes](screenshots/06-fs01-file-hashes.png)

These are the file hashes for `Report_1.txt` and `Ledger_Archive.bin` on FS01, the baseline for the copied data.

### 8. Set up DFS Replication

On DC01 I created the replication group `RG-Finance` with FS01 and FS02 as members and FS01 as the primary member, so its copy is authoritative during the first sync:

```powershell
New-DfsReplicationGroup -GroupName "RG-Finance" | New-DfsReplicatedFolder -FolderName "Finance" | Add-DfsrMember -ComputerName FS01, FS02; Add-DfsrConnection -GroupName "RG-Finance" -SourceComputerName FS01 -DestinationComputerName FS02
Set-DfsrMembership -GroupName "RG-Finance" -FolderName "Finance" -ComputerName FS01 -ContentPath "C:\Shares\Finance" -PrimaryMember $true -StagingPathQuotaInMB 4096 -Force; Set-DfsrMembership -GroupName "RG-Finance" -FolderName "Finance" -ComputerName FS02 -ContentPath "C:\Shares\Finance" -StagingPathQuotaInMB 4096 -Force; Update-DfsrConfigurationFromAD -ComputerName FS01, FS02
```

To prove replication worked, I wrote a file on FS01 and read it back from FS02:

```powershell
Invoke-Command -ComputerName FS01 { Set-Content C:\Shares\Finance\ReplicationTest.txt "Written on FS01 at $(Get-Date)" }; Start-Sleep 20; Invoke-Command -ComputerName FS02 { Get-Content C:\Shares\Finance\ReplicationTest.txt }
```

![Replication test](screenshots/07-replication-test.png)

FS02 returned `Written on FS01 at 12/21/2026 03:18:12`. A change made on FS01 reached FS02 within the 20-second wait.

### 9. Cut over to FS02

On DC01 I added FS02 as a second namespace target, then took FS01 offline so only one server is active. DFS Replication does not lock files across servers, so keeping a single active target avoids edit conflicts.

```powershell
New-DfsnFolderTarget -Path "\\lab.local\Files\Finance" -TargetPath "\\FS02\Finance"; Set-DfsnFolderTarget -Path "\\lab.local\Files\Finance" -TargetPath "\\FS01\Finance" -State Offline
```

![DFS tab showing FS02 active](screenshots/08-dfs-tab-fs02-active.png)

On CLIENT01, the same F: drive now shows `\\FS02\Finance` as Active, and the Finance files still load. The user didn't have to change anything. FS01 stays in the replication group, so it remains current.

### 10. Check replication health

```powershell
Write-DfsrHealthReport -GroupName "RG-Finance" -ReferenceComputerName FS01 -MemberComputerName FS01, FS02 -Path C:\Reports
```

![DFSR health report](screenshots/09-dfsr-health-report.png)

The report covers 2 of 2 servers in `RG-Finance` and shows 0 servers with DFS Replication errors and 0 with warnings.

---

## Troubleshooting

These are the issues I actually hit during the build.

| Issue | Cause | Fix |
|---|---|---|
| `terraform apply` failed with a quota error for the B-series v2 VM size | The subscription's quota for that VM family was 0 | Switched to a size family with available quota |
| `Standard_B2s` failed with `SkuNotAvailable` in East US | Azure capacity restriction for that size in the region | Switched to `Standard_D2as_v4`, which deployed |
| The Add Roles and Features wizard on DC01 wouldn't advance | The wizard's Next button stayed grayed out | Canceled the wizard and installed the roles with PowerShell |
| `Invoke-Command` to FS02 failed: "Kerberos authentication: Cannot find the computer FS02" | FS02 was in Active Directory, but `Resolve-DnsName FS02.lab.local` returned "DNS name does not exist", so there was no DNS record for it | Added the record on DC01 with `Add-DnsServerResourceRecordA -ZoneName lab.local -Name FS02 -IPv4Address 10.0.1.6`. Joining the domain and registering in DNS are two separate checks |
| CLIENT01 showed as not in Active Directory | The earlier domain join hadn't completed | Rejoined CLIENT01 to `lab.local` |
| `Invoke-Command` to CLIENT01 failed with a WinRM timeout | Windows 11 doesn't enable PowerShell remoting by default, unlike Windows Server | Ran the command locally on CLIENT01 instead |
| `Get-DfsrFileHash` not recognized on FS02 | The DFS Replication feature and its tools weren't installed on FS02 yet | Installed `FS-DFS-Replication` with management tools on FS02 |
| Disconnected from all VMs at 10 PM | The Terraform auto-shutdown schedule stopped the VMs | Started the VMs again with `az vm start`, DC01 first |

---

## Skills Demonstrated

- Infrastructure as code with Terraform on Azure (networking, NSG rules, VMs, auto-shutdown).
- Active Directory: domain build, OUs, security groups, users, domain joins, DNS records.
- SMB/CIFS file shares with NTFS permissions locked to a security group, and `icacls` permission backups.
- DFS Namespaces: domain-based namespace, folder targets, referral cache time, cutover by changing target state.
- DFS Replication: pre-seeding with robocopy, replication groups, primary member, replication testing, health reports.
- Troubleshooting across DNS, Kerberos, WinRM, Azure quotas, and Azure capacity.

## Follow-up Work

Not yet completed in this lab:

- A timed rollback drill: bringing FS01 back online and FS02 offline, then reversing it.
- Support-ticket drills: stale Kerberos tickets after a group change, a replication backlog from a stopped DFSR service, file conflicts and recovery from ConflictAndDeleted, cached DFS referrals after cutover, and restoring permissions from the `icacls` backup.

## Cleanup

To stop compute charges and keep the lab:

```powershell
az vm deallocate --ids $(az vm list -g rg-dfs-lab --query "[].id" -o tsv)
```

To delete everything:

```powershell
terraform destroy
```
