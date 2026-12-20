# GCP Infrastructure Automation with Terraform

![Terraform](https://img.shields.io/badge/Terraform-7B42BC?style=for-the-badge&logo=terraform&logoColor=white)
![Google Cloud](https://img.shields.io/badge/Google%20Cloud-4285F4?style=for-the-badge&logo=googlecloud&logoColor=white)
![Cloud Storage](https://img.shields.io/badge/Cloud%20Storage-4285F4?style=for-the-badge&logo=googlecloudstorage&logoColor=white)
![VS Code](https://img.shields.io/badge/VS%20Code-007ACC?style=for-the-badge&logo=visualstudiocode&logoColor=white)

---

## Overview

In this project, I used **Terraform** to build the network for a Google Cloud (GCP) project. Instead of clicking through the GCP Console, I described the network in code and let Terraform create it for me.

With Terraform, I:

- Created a custom **VPC**, which is a private network in the cloud.
- Created **six subnets** inside it, with their IP ranges calculated automatically.
- Looked up the available **zones** in my region instead of typing them in by hand.
- Moved the **state file**, which is Terraform's record of what it has built, into a **Google Cloud Storage** bucket.
- Confirmed that what Terraform believes exists matches what is actually running in GCP.

### What I set out to do

1. Set up Terraform to work with Google Cloud.
2. Sign Terraform in to GCP.
3. Create a custom VPC with Terraform.
4. Create six subnets inside the VPC.
5. Move hard-coded values into input variables.
6. Look up the available zones with a data source.
7. Use `count`, `length()` and `cidrsubnet()` to create the subnets without repeating myself.
8. Store the Terraform state in a Google Cloud Storage bucket.
9. Check that Terraform tracks the real infrastructure correctly.

---

## Tools I Used

| Tool | What I used it for |
|---|---|
| Google Cloud Platform | The cloud where everything is built |
| Terraform | Writing the infrastructure as code |
| Google Cloud CLI (`gcloud`) | Signing in and managing GCP from the terminal |
| Google Cloud Storage | Storing the Terraform state remotely |
| PowerShell | Running Terraform and `gcloud` commands |
| Visual Studio Code | Writing the Terraform files |

---

## Step 1: Set Up Terraform and Sign In to GCP

I installed Terraform on my Windows computer and set up the Google Cloud CLI so it could connect to my GCP project.

To let Terraform sign in as me, I used **Application Default Credentials (ADC)**:

```powershell
gcloud auth application-default login
```

A browser window opened and I signed in. After that, Terraform's Google provider could find my credentials on its own.

Then I told `gcloud` which project to work with:

```powershell
gcloud config set project emmanuel-tetrayx
```

---

## Step 2: Configure the Google Provider

In `main.tf`, I told Terraform which provider to download and which version to use:

```hcl
terraform {
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 7.0"
    }
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
}
```

![](./images/1.jpg)

The **provider** is the plugin that lets Terraform talk to GCP. The project and region come from variables, so nothing is hard-coded in this block.

---

## Step 3: Create the Custom VPC

I created the VPC using the `google_compute_network` resource:

```hcl
resource "google_compute_network" "nexus_vpc" {
  name                    = var.vpc_name
  auto_create_subnetworks = false
  routing_mode            = "REGIONAL"
}
```

![](./images/2.jpg)

Here is what the main lines do:

- `name` uses the VPC name from my variables.
- `auto_create_subnetworks = false` makes this a **custom-mode** VPC. GCP does not create subnets automatically in every region, so I decide what gets created.
- `routing_mode = "REGIONAL"` keeps routing within the region.

I chose custom mode because I wanted full control over the subnets and their IP ranges.

---

## Step 4: Look Up Zones with a Data Source

Instead of typing in the zone names myself, I asked GCP which zones were available:

```hcl
data "google_compute_zones" "available" {
  project = var.project_id
  region  = var.region
  status  = "UP"
}

output "available_zones" {
  description = "Available zones in our selected region"
  value       = data.google_compute_zones.available.names
}
```

![](./images/3.jpg)

A `data` block **reads** information that already exists and does not create anything. A `resource` block is the one that builds things.

The zones that came back were:

- `africa-south1-a`
- `africa-south1-b`
- `africa-south1-c`

Since the zones come straight from GCP, I do not have to keep a list up to date myself.

---

## Step 5: Move Values into Variables

It is easy to type values straight into a resource at the start. I moved mine into `variables.tf` so the code is easier to reuse and maintain.

### variables.tf

```hcl
variable "project_id" {
  description = "The GCP project ID"
  type        = string
}

variable "region" {
  description = "The GCP region for our infrastructure"
  type        = string
}

variable "vpc_name" {
  description = "The name of our custom VPC"
  type        = string
}

variable "subnet_count" {
  description = "Number of subnets to create"
  type        = number
  default     = 6
}

variable "network_cidr" {
  description = "The overall IPv4 range for our VPC subnet allocation"
  type        = string
  default     = "10.20.0.0/16"
}

variable "subnet_names" {
  description = "Names of the six subnets"
  type        = list(string)
}
```

![](./images/4.jpg)

### terraform.tfvars

The actual values live in a separate file:

```hcl
project_id = "emmanuel-tetrayx"
region     = "africa-south1"
vpc_name   = "nexus-vpc"

subnet_names = [
  "nexus-public-subnet-a",
  "nexus-public-subnet-b",
  "nexus-private-app-a",
  "nexus-private-app-b",
  "nexus-private-data-a",
  "nexus-private-data-b"
]
```

![](./images/5.jpg)

### Why I used variables

If I want a different region or VPC name, I only change one line in `terraform.tfvars`. I never have to touch the resource code. The `subnet_count` and `network_cidr` variables have default values, so I did not need to include them in the `.tfvars` file.

---

## Step 6: Create Six Subnets with One Block

At first, I wrote out all six subnet blocks by hand, one for each subnet. It worked, but I was repeating the same code six times.

![](./images/6.jpg)

To make it shorter and easier to manage, I rewrote it as a single block. I used `count` together with `length()`, `min()` and `cidrsubnet()`:

```hcl
resource "google_compute_subnetwork" "subnets" {
  count = min(var.subnet_count, length(var.subnet_names))

  name          = var.subnet_names[count.index]
  ip_cidr_range = cidrsubnet(var.network_cidr, 8, count.index + 1)
  region        = var.region
  network       = google_compute_network.nexus_vpc.id
}
```

![](./images/7.jpg)

### What each part means

- **`count`** tells Terraform how many copies of the resource to create.
- **`count.index`** is the number of the copy Terraform is working on, starting from `0`. For six subnets, that is `0` to `5`.
- **`length()`** counts how many items are in a list.
- **`min()`** picks the smaller of two numbers. Here, it stops Terraform from trying to create more subnets than I have names for.
- **`cidrsubnet()`** works out subnet IP ranges from a larger range.

The line that does the calculation is:

```hcl
cidrsubnet(var.network_cidr, 8, count.index + 1)
```

It takes `10.20.0.0/16`, adds 8 bits to make `/24` networks, and uses the copy number to choose which one. The `+ 1` means the first subnet starts at `10.20.1.0` instead of `10.20.0.0`.

### The subnets I got

| Subnet | CIDR range |
|---|---|
| `nexus-public-subnet-a` | `10.20.1.0/24` |
| `nexus-public-subnet-b` | `10.20.2.0/24` |
| `nexus-private-app-a` | `10.20.3.0/24` |
| `nexus-private-app-b` | `10.20.4.0/24` |
| `nexus-private-data-a` | `10.20.5.0/24` |
| `nexus-private-data-b` | `10.20.6.0/24` |

All six were created in `africa-south1`.

**A couple of things worth pointing out:**

1. The words `public` and `private` in the names are only labels. They do not make a subnet public or private. That depends on routes, external IPs, firewall rules, and Cloud NAT.
2. The `a` and `b` at the end are just a naming habit. In GCP, subnets belong to a **region**, not a zone.

---

![](./images/8.jpg)

## Step 7: Store Terraform State in Google Cloud Storage

Terraform keeps a **state file** that records everything it manages. By default, this file sits on your own computer as `terraform.tfstate`. I moved mine into a storage bucket.

### Create the bucket

I created this bucket:

```text
nuelrl-dev-terraform-state-2026
```

It is located in `africa-south1`, with uniform bucket-level access turned on.

### Tell Terraform to use it

I added a backend block inside the `terraform` block in `main.tf`:

```hcl
backend "gcs" {
  bucket = "nuelrl-dev-terraform-state-2026"
  prefix = "terraform/state"
}
```

The bucket is where the state is stored, and the prefix is the folder path inside it.

### Move the existing state

```powershell
terraform init -migrate-state
```

This set up the new backend and copied my local state into the bucket. I then confirmed that the state file was there:

```text
gs://nuelrl-dev-terraform-state-2026/terraform/state/default.tfstate
```

![](./images/9.jpg)

### Why remote state matters

- The state is no longer stuck on a single computer.
- A team, or an automated pipeline, can work from the same state.
- The GCS backend **locks** the state, so two people cannot change it at the same time.

**A note on safety:** state files can contain sensitive data. The bucket should only be open to the people who need it, and it should be protected from accidental deletion.

---

## Commands I Used

| Command | What it does |
|---|---|
| `terraform init` | Sets up the folder and downloads the provider |
| `terraform init -migrate-state` | Sets up a new backend and moves the existing state into it |
| `terraform fmt` | Tidies up the formatting of the files |
| `terraform validate` | Checks the code for mistakes |
| `terraform plan` | Shows what Terraform is about to change |
| `terraform apply` | Makes the changes |
| `terraform state list` | Lists everything Terraform is tracking |

---

## Results

### What Terraform is tracking

I ran `terraform state list` and got:

```text
data.google_compute_zones.available
google_compute_network.nexus_vpc
google_compute_subnetwork.subnets[0]
google_compute_subnetwork.subnets[1]
google_compute_subnetwork.subnets[2]
google_compute_subnetwork.subnets[3]
google_compute_subnetwork.subnets[4]
google_compute_subnetwork.subnets[5]
```

That is one VPC, six subnets, and the zones data source, which is exactly what I expected.

### Is the state in the bucket?

```powershell
gcloud storage ls gs://nuelrl-dev-terraform-state-2026/terraform/state/
```

The state file was there.

![](./images/10.jpg)

### Does the real infrastructure match the code?

```powershell
terraform plan
```

The final plan returned:

```text
No changes. Your infrastructure matches the configuration.
```

This is the check I care about most. It means that what is written in my files and what is deployed in GCP agree with each other.

### Project folder

```text
Desktop/
└── terraform-gcp/
    ├── main.tf
    ├── variables.tf
    ├── terraform.tfvars
    ├── .terraform/
    ├── .terraform.lock.hcl
    └── terraform.tfstate
```

The `.terraform/` folder and the local `terraform.tfstate` are left over from the first setup and the state move. With the GCS backend in place, Terraform now uses the remote state. The `.terraform.lock.hcl` file records which provider versions I used, and it should be committed to version control.

**Before pushing to GitHub:** never commit credentials, private keys, or state files. It is also worth reading through `terraform.tfvars` first, in case it holds anything sensitive.

---

## What I Learned

### Signing in is not the same as being allowed

ADC gives Terraform an identity, and IAM decides what that identity can do. Terraform finds ADC on its own, so I never had to put credentials in my files.

### Resources and data sources are different

- A **resource** is something Terraform creates and manages.
- A **data source** is something Terraform only looks up.

The zones lookup was a good example of reading from the cloud instead of typing things in.

### Variables make code reusable

Moving values out of the resource blocks meant I could change the region or the VPC name in one place.

### Repeating without copy and paste

`count`, `count.index`, `length()` and `cidrsubnet()` together let one block build six subnets, with each IP range calculated for me.

### Creating a bucket does not turn on remote state

Creating the bucket was only half of the job. I also had to add the backend block and run:

```powershell
terraform init -migrate-state
```

After that, I checked that the state file was really in the bucket.

### State locking

While running commands, I saw this message:

```text
Acquiring state lock. This may take a few moments...
```

This is normal with a remote backend. Terraform locks the state before it works on it and releases the lock when it finishes, so two runs cannot clash.

---

## What I Would Improve Later

- **Lock down the state bucket** so only the right people and service accounts can reach it, and protect it from accidental deletion.
- **Use a service account** with only the permissions Terraform needs, instead of my own account.
- **Keep secrets out of the files.** Anything sensitive should come from a secrets manager, not from a `.tfvars` file in a repository.
- **Add a `.gitignore`** for state files, `.terraform/` and anything private.
- **Use separate state for each environment** (dev, test, prod) so they cannot affect each other.

---

## Scope of This Project

This project covers the **first part** of the Terraform work: the VPC, the subnets, the zones lookup, and remote state.

It does not include virtual machines, firewall rules, Cloud NAT, load balancers, or deploying an application. Those come in the next stages.

---

## Project Outcome

I built a network on Google Cloud using Terraform. It has a custom VPC called `nexus-vpc` and six subnets with calculated IP ranges. The values live in variables, the zones are looked up from GCP, and the state is stored safely in a Cloud Storage bucket. My last `terraform plan` showed no changes, so the code and the real infrastructure match.

**My biggest takeaway:** Terraform is more than a faster way to click buttons. It gives me a written record of exactly what my infrastructure should look like, and a way to prove that it still does.

---

**Project status:** Part One completed

**GCP project:** `emmanuel-tetrayx`

**Region:** `africa-south1`

**Tool:** Terraform

**Remote state:** Google Cloud Storage