# GCP Infrastructure Automation with Terraform — Part 2

![Terraform](https://img.shields.io/badge/Terraform-7B42BC?style=for-the-badge&logo=terraform&logoColor=white)
![Google Cloud](https://img.shields.io/badge/Google%20Cloud-4285F4?style=for-the-badge&logo=googlecloud&logoColor=white)
![Cloud SQL](https://img.shields.io/badge/Cloud%20SQL-MySQL-4479A1?style=for-the-badge&logo=mysql&logoColor=white)
![Cloud Storage](https://img.shields.io/badge/Cloud%20Storage-4285F4?style=for-the-badge&logo=googlecloudstorage&logoColor=white)
![Nginx](https://img.shields.io/badge/Nginx-009639?style=for-the-badge&logo=nginx&logoColor=white)
![Apache](https://img.shields.io/badge/Apache-D22128?style=for-the-badge&logo=apache&logoColor=white)
![PHP](https://img.shields.io/badge/PHP-777BB4?style=for-the-badge&logo=php&logoColor=white)
![WordPress](https://img.shields.io/badge/WordPress-21759B?style=for-the-badge&logo=wordpress&logoColor=white)

---

## Overview

In [Part 1](../project-16/Readme.md), I laid the Terraform foundations: the Google Cloud provider, a VPC, six subnets, input variables and remote state in a storage bucket. In [Task 15](../project-15/Readme.md), I then built the full Nexus infrastructure by hand in the Google Cloud Console, which taught me how each component works.

The catch is that a manual build is hard to repeat, and it's easy to miss a step. So in this part, I rebuilt the infrastructure with **Terraform and the Google Cloud CLI (`gcloud`)**.

**Repository:** [terraform-gcp](https://github.com/NUELRL/terraform-gcp)

### Why Infrastructure as Code

- **Recovery:** deleted or broken resources can be rebuilt from code.
- **Consistency:** a test environment can match production, with fewer manual errors.
- **Review:** changes are tracked in Git and can be checked before they go live.
- **Documentation:** the code records what exists.

### What I built

- A custom VPC with six subnets and a proxy-only subnet
- A Cloud Router and Cloud NAT with a reserved static IP
- Firewall rules and a bastion host
- An Nginx reverse proxy in a regional Managed Instance Group (MIG), with auto-healing and autoscaling
- A global external HTTP load balancer
- WordPress and Tooling servers, each in its own MIG
- Two internal load balancers, built as Terraform modules
- A Cloud SQL MySQL database for the Tooling app

### Request flow

![](./images/image.png)

> [!NOTE]
> The yellow warning boxes are things I'd do differently, and what I plan to do for production.

---

## 1. Authentication

I worked from Windows PowerShell in `C:\Users\USER\Desktop\terraform-gcp`, with the Google Cloud CLI already installed.

```powershell
gcloud auth login
gcloud config set project emmanuel-tetrayx
gcloud auth application-default login
```

`gcloud auth login` signs in the CLI. `gcloud auth application-default login` creates **Application Default Credentials (ADC)**, which Terraform's Google provider uses.

I used ADC with my own account because I was still working through the IAM permissions for a service account. I declined the default Compute Engine region and zone, since my Terraform files set the region.

---

## 2. Project Structure

I split the configuration into files by purpose:

```text
terraform-gcp/
├── .gitignore
├── .terraform.lock.hcl
├── main.tf
├── variables.tf
├── locals.tf
├── cloud_router.tf
├── cloud_nat.tf
├── proxy_subnet.tf
├── firewall.tf
├── bastion.tf
├── instance_template.tf
├── mig.tf
├── app_autoscaler.tf
├── app_health_check.tf
├── external-lb.tf
├── wordpress_template.tf
├── wordpress_mig.tf
├── wordpress_health_check.tf
├── wordpress_firewall.tf
├── tooling_template.tf
├── tooling_mig.tf
├── tooling_health_check.tf
├── tooling_firewall.tf
├── cloud_sql.tf
├── wp-internal-lb/        (module)
└── tooling-internal-lb/   (module)
```

Terraform reads all `.tf` files in a folder as one project, so the split is only for readability. The two load balancer folders are modules called by the main project.

### Provider and remote state

```hcl
terraform {
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 7.0"
    }
  }

  backend "gcs" {
    bucket = "nuelrl-dev-terraform-state-2026"
    prefix = "terraform/state"
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
}
```

State is stored in Cloud Storage rather than only on my laptop.

### Variables and locals

Shared inputs are defined in `variables.tf`:

```hcl
variable "project_id" {
  description = "The GCP project ID"
  type        = string
}

variable "region" {
  description = "The GCP region for the infrastructure"
  type        = string
}

variable "subnet_count" {
  description = "Number of subnets to create"
  type        = number
  default     = 6
}

variable "network_cidr" {
  description = "The overall IPv4 range allocated to the VPC subnets"
  type        = string
  default     = "10.20.0.0/16"
}

variable "db_password" {
  description = "Password for the Tooling Cloud SQL application user"
  type        = string
  sensitive   = true
}
```

Other variables cover subnet names, environment labels, ownership, SSH settings and my admin source CIDR. Note that `sensitive = true` hides a value in some Terraform output but does **not** encrypt it in state.

Common labels are defined in `locals.tf`:

```hcl
locals {
  common_labels = merge(
    var.default_labels,
    {
      environment = var.environment
      project     = var.project_name
      owner       = var.owner
      managed_by  = var.managed_by
    }
  )
}
```

> [!WARNING]
> $\color{gold}{\textbf{Labels defined, but never used}}$
>
> I created `local.common_labels` but never referenced it in any resource, so the labels aren't helping me organise anything or track costs.
>
> **For production, I'll** add `labels = local.common_labels` to every resource that supports labels.

---

## 3. Network

A data source lists the available zones in the region. It only reads information and creates nothing.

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

### Cloud Router and Cloud NAT

The application servers have no public IPs but still need to download packages and code. Cloud NAT, which requires a Cloud Router, provides that outbound access. I reserved a static IP (shown here as `<nat-static-ip>`) so that outbound traffic always uses one address.

```hcl
resource "google_compute_router" "nexus_router" {
  name    = "nexus-cloud-router"
  region  = var.region
  network = google_compute_network.nexus_vpc.id
}
```
![](./images/1.jpg) 


```hcl
resource "google_compute_address" "nat_static_ip" {
  name         = "nexus-nat-static-ip"
  region       = var.region
  address_type = "EXTERNAL"
  network_tier = "PREMIUM"
}
resource "google_compute_router_nat" "nexus_nat" {
  name   = "nexus-cloud-nat"
  router = google_compute_router.nexus_router.name
  region = var.region

  nat_ip_allocate_option = "MANUAL_ONLY"

  nat_ips = [
    google_compute_address.nat_static_ip.self_link
  ]

  source_subnetwork_ip_ranges_to_nat = "LIST_OF_SUBNETWORKS"

  subnetwork {
    name                    = google_compute_subnetwork.subnets[2].id
    source_ip_ranges_to_nat = ["ALL_IP_RANGES"]
  }

  # ...the same block repeats for subnets[3], subnets[4] and subnets[5]
}
```
![](./images/2.jpg) 

### Proxy-only subnet

The internal load balancers need a dedicated subnet for Google's managed proxies.

```hcl
resource "google_compute_subnetwork" "proxy_only_subnet" {
  name          = "nexus-proxy-only-subnet"
  ip_cidr_range = "10.20.8.0/23"
  region        = var.region
  network       = google_compute_network.nexus_vpc.id

  purpose = "REGIONAL_MANAGED_PROXY"
  role    = "ACTIVE"
}
```

---

## 4. Firewall Rules and Bastion Host

`firewall.tf` covers SSH to the bastion, SSH from the bastion to the app servers, internal HTTP and Google's health checks (`35.191.0.0/16` and `130.211.0.0/22`). WordPress and Tooling have separate firewall files because they use different network tags and accept traffic from the proxy-only subnet.

SSH to the bastion is allowed only from my admin address:

```hcl
resource "google_compute_firewall" "allow_bastion_ssh" {
  name      = "nexus-allow-bastion-ssh"
  network   = google_compute_network.nexus_vpc.name
  direction = "INGRESS"
  priority  = 1000

  source_ranges = [var.admin_source_cidr]
  target_tags   = ["nexus-bastion"]

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}
```
![](./images/3.jpg) 

The bastion sits in the first public subnet. The `access_config` block gives it an external IP, so the application servers do not need one.

![](./images/17.jpg) 

```hcl
resource "google_compute_instance" "bastion" {
  name         = "nexus-bastion-a"
  machine_type = "e2-micro"
  zone         = "africa-south1-a"

  tags = ["nexus-bastion"]

  boot_disk {
    initialize_params {
      image = "debian-cloud/debian-12"
      size  = 10
      type  = "pd-balanced"
    }
  }

  network_interface {
    subnetwork = google_compute_subnetwork.subnets[0].id

    access_config {
      // Assign an ephemeral external IP
    }
  }

  metadata = {
    ssh-keys = "${var.ssh_user}:${file(var.ssh_public_key_path)}"
  }
}
```

---

## 5. DNS Configuration

I registered `nuelrl.site` with **Namecheap** and used **Google Cloud DNS** to host its records, so visitors can use the domain instead of the load balancer's IP address. I set this up in the consoles, not with Terraform. The records point to the external load balancer described in section 6.

### Public zone

In Google Cloud DNS, I created a public zone named `nuelrl-public-zone` for `nuelrl.site`. Google assigned it four nameservers:

- `ns-cloud-d1.googledomains.com`
- `ns-cloud-d2.googledomains.com`
- `ns-cloud-d3.googledomains.com`
- `ns-cloud-d4.googledomains.com`

![](./images/13.jpg)

### Nameserver delegation

In Namecheap, I opened the settings for `nuelrl.site`, chose **Custom DNS** under **Nameservers**, entered the four nameservers and saved. Namecheap is still the registrar; only DNS hosting moved to Google.

![](./images/15.jpg) 

### A records

| DNS name | Type | Destination | Served by |
|---|---|---|---|
| `nuelrl.site` | A | `8.233.185.212` | WordPress |
| `www.nuelrl.site` | A | `8.233.185.212` | WordPress |
| `tooling.nuelrl.site` | A | `8.233.185.212` | Tooling |

All three names share one IP. Nginx reads the HTTP `Host` header and forwards each request to the matching internal load balancer.

### Request flow

DNS only returns the IP address. The browser then connects to the load balancer directly.

```text
User's browser  ── DNS lookup ──►  Google Cloud DNS
      |                            (returns 8.233.185.212)
      | HTTP request
      v
External HTTP Load Balancer
      |
      v
Nginx Reverse Proxy
      |
      +----------------------+
      |                      |
      v                      v
WordPress Internal LB   Tooling Internal LB
    10.20.3.9              10.20.3.10
```

### Verification

After allowing time for the changes to propagate, I could check the delegation and records from PowerShell. Each A record should return `8.233.185.212`.

```powershell
nslookup -type=NS nuelrl.site
nslookup nuelrl.site
nslookup www.nuelrl.site
nslookup tooling.nuelrl.site
```
![](./images/14.jpg) 

---

## 6. Nginx Proxy and External Load Balancer

A request passes through the external load balancer, the Nginx proxy and then the internal load balancer for the relevant app.

### Instance template

`instance_template.tf` defines a Debian 12 `e2-micro` machine with a 10 GB disk in the private app subnet. Templates cannot be edited, so this setting creates a replacement before the old one is removed:

```hcl
lifecycle {
  create_before_destroy = true
}
```
![](./images/4.jpg) 

The startup script installs Nginx:

```bash
#!/bin/bash
set -e

apt-get update
apt-get install -y nginx
```

It then configures the proxy targets, forwards the visitor's details and adds a health page:

```nginx
proxy_pass http://10.20.3.9;     # WordPress
proxy_pass http://10.20.3.10;    # Tooling

proxy_set_header Host $host;
proxy_set_header X-Real-IP $remote_addr;
proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
proxy_set_header X-Forwarded-Proto $scheme;

location = /health {
    default_type text/plain;
    return 200 "healthy";
}
```

Finally, it tests the configuration and restarts Nginx:

```bash
nginx -t
systemctl enable nginx
systemctl restart nginx
```

> [!WARNING]
> $\color{gold}{\textbf{Hardcoded load balancer IPs in Nginx}}$
>
> I typed the internal IPs straight into the Nginx config. If they ever change, I'll have to edit it by hand, because Terraform doesn't know the two are linked.
>
> **For production, I'll** pass the module outputs into the script as template variables, for example `proxy_pass http://${wordpress_backend_ip};`, filled from `module.wordpress_internal_lb.wordpress_internal_ip`.

### Managed Instance Group

```hcl
resource "google_compute_region_instance_group_manager" "app_mig" {
  name               = "nexus-app-mig"
  region             = var.region
  base_instance_name = "nexus-app"

  auto_healing_policies {
    health_check      = google_compute_health_check.app_health_check.id
    initial_delay_sec = 300
  }

  update_policy {
    type                  = "PROACTIVE"
    minimal_action        = "REPLACE"
    max_surge_fixed       = 2
    max_unavailable_fixed = 0
    replacement_method    = "SUBSTITUTE"
  }

  distribution_policy_zones = [
    "africa-south1-a",
    "africa-south1-b"
  ]

  version {
    instance_template = google_compute_instance_template.app_template.id
  }

  named_port {
    name = "http"
    port = 80
  }

  target_size = 2
}
```
![](./images/5.jpg) 


> [!WARNING]
> $\color{gold}{\textbf{Hardcoded availability zones}}$
>
> I typed the zones straight into `distribution_policy_zones`, which ties my setup to them even though I already have a data source that finds available zones.
>
> **For production, I'll** make the zones a variable, or build the list from the data source, and validate the selection.

### Health check and autoscaler

The group keeps between two and four servers, targeting 60% CPU.

```hcl
resource "google_compute_health_check" "app_health_check" {
  name = "nexus-app-health-check"

  check_interval_sec  = 10
  timeout_sec         = 5
  healthy_threshold   = 2
  unhealthy_threshold = 3

  http_health_check {
    port         = 80
    request_path = "/health"
  }
}
```
![](./images/6.jpg) 

```hcl
resource "google_compute_region_autoscaler" "app_autoscaler" {
  name   = "nexus-app-autoscaler"
  region = var.region
  target = google_compute_region_instance_group_manager.app_mig.id

  autoscaling_policy {
    min_replicas    = 2
    max_replicas    = 4
    cooldown_period = 60

    cpu_utilization {
      target = 0.60
    }
  }
}
```
![](./images/7.jpg) 

### Global external load balancer

`external-lb.tf` defines a global IP, a health check, a backend service, a URL map, an HTTP proxy and a forwarding rule on port 80.

```hcl
resource "google_compute_global_address" "nexus_lb_ip" {
  name         = "nexus-global-lb-ip"
  address_type = "EXTERNAL"
  ip_version   = "IPV4"
}

resource "google_compute_health_check" "nexus_lb_health_check" {
  name = "nexus-lb-health-check"

  check_interval_sec  = 5
  timeout_sec         = 5
  healthy_threshold   = 2
  unhealthy_threshold = 2

  http_health_check {
    port         = 80
    request_path = "/health"
  }
}

resource "google_compute_backend_service" "nexus_backend" {
  name                  = "nexus-app-backend"
  protocol              = "HTTP"
  port_name             = "http"
  load_balancing_scheme = "EXTERNAL_MANAGED"

  health_checks = [
    google_compute_health_check.nexus_lb_health_check.id
  ]

  backend {
    group           = google_compute_region_instance_group_manager.app_mig.instance_group
    balancing_mode  = "UTILIZATION"
    max_utilization = 0.8
    capacity_scaler = 1.0
  }
}

resource "google_compute_url_map" "nexus_url_map" {
  name            = "nexus-app-url-map"
  default_service = google_compute_backend_service.nexus_backend.id
}

resource "google_compute_target_http_proxy" "nexus_http_proxy" {
  name    = "nexus-http-proxy"
  url_map = google_compute_url_map.nexus_url_map.id
}

resource "google_compute_global_forwarding_rule" "nexus_http_forwarding" {
  name                  = "nexus-http-forwarding-rule"
  ip_address            = google_compute_global_address.nexus_lb_ip.address
  ip_protocol           = "TCP"
  port_range            = "80"
  target                = google_compute_target_http_proxy.nexus_http_proxy.id
  load_balancing_scheme = "EXTERNAL_MANAGED"
}
```
![](./images/8.jpg) 
HTTPS is not yet configured.

---

## 7. WordPress Tier

The template uses Ubuntu 24.04 LTS on an `e2-micro` machine with a 10 GB disk in the private app subnet. The startup script installs Apache, PHP and WordPress:

```bash
apt-get update

DEBIAN_FRONTEND=noninteractive apt-get install -y \
  apache2 \
  php \
  libapache2-mod-php \
  php-mysql \
  php-curl \
  php-gd \
  php-mbstring \
  php-xml \
  php-zip \
  php-intl \
  curl \
  tar

curl -fsSL https://wordpress.org/latest.tar.gz \
  -o /tmp/wordpress.tar.gz

tar -xzf /tmp/wordpress.tar.gz \
  --strip-components=1 \
  -C /var/www/html

chown -R www-data:www-data /var/www/html

a2enmod rewrite
systemctl restart apache2

echo "healthy" > /var/www/html/health
```

The MIG runs two servers across two zones, with auto-healing, a proactive update policy, an HTTP named port and a `/health` check. Its firewall file allows health-check traffic, proxy traffic and SSH from the bastion.

The setup wizard and database connection are not yet automated or completed.

---

## 8. Tooling Tier and Database

### Servers

The template uses Debian 13 on an `e2-micro` machine with a 10 GB `pd-standard` disk in the private app subnet. The startup script installs the dependencies and deploys the app:

```bash
apt-get update

apt-get install -y \
  apache2 \
  git \
  php \
  libapache2-mod-php \
  php-mysql \
  php-cli \
  python3 \
  rsync

REPO_URL="https://github.com/NUELRL/tooling.git"
APP_DIR="/opt/tooling"
WEB_ROOT="/var/www/html"

git clone --depth 1 "$REPO_URL" "$APP_DIR"

mkdir -p "$WEB_ROOT"
rsync -a --delete "$APP_DIR/html/" "$WEB_ROOT/"
```

The app was originally built for Kubernetes and pointed to `mysql.tooling.svc.cluster.local`, which only resolves inside a cluster. A Python script in the startup script replaces that connection in `functions.php`, after confirming the original line exists. The new connection uses `mysqli_init()` and `mysqli_real_connect()` with:

- The Cloud SQL public IP, port `3306`
- Database `tooling` and user `tooling_app`
- A password supplied through a Terraform variable

The script also creates an Apache virtual host for `tooling.nuelrl.site`, enables rewrite support and the new site, disables the default site, restarts Apache and creates the `/health` file.

> [!WARNING]
> $\color{gold}{\textbf{Database password inside the startup script}}$
>
> I wrapped the password in Base64 inside the script:
>
> ```hcl
> DB_PASSWORD="$(printf '%s' '${base64encode(var.db_password)}' | base64 -d)"
> ```
>
> But Base64 is encoding, not encryption. My password still ends up in Terraform state, and anyone with enough access can read the startup script and instance metadata.
>
> **For production, I'll** store it in Google Secret Manager, give the VM's service account narrow read permission, and fetch it at startup.

### Cloud SQL

```hcl
resource "google_sql_database_instance" "tooling_mysql" {
  name                = "nexus-tooling-mysql"
  database_version    = "MYSQL_8_4"
  region              = var.region
  deletion_protection = false

  settings {
    tier              = "db-custom-1-3840"
    edition           = "ENTERPRISE"
    disk_type         = "PD_HDD"
    disk_size         = 10
    disk_autoresize   = true
    availability_type = "ZONAL"

    ip_configuration {
      ipv4_enabled = true
      ssl_mode     = "ALLOW_UNENCRYPTED_AND_ENCRYPTED"

      authorized_networks {
        name  = "nexus-cloud-nat"
        value = "${google_compute_address.nat_static_ip.address}/32"
      }
    }
  }
}

resource "google_sql_database" "tooling_database" {
  name     = "tooling"
  instance = google_sql_database_instance.tooling_mysql.name
}

resource "google_sql_user" "tooling_app" {
  name     = "tooling_app"
  instance = google_sql_database_instance.tooling_mysql.name
  password = var.db_password
}

output "tooling_mysql_public_ip" {
  description = "Public IP address of the Tooling Cloud SQL instance"
  value       = google_sql_database_instance.tooling_mysql.public_ip_address
}

output "cloud_nat_static_ip" {
  description = "Reserved external IP used by private VMs for internet egress"
  value       = google_compute_address.nat_static_ip.address
}
```

This is a single-zone instance, not a high-availability one. The private servers reach it through NAT, so the only authorised network is `<nat-static-ip>/32`.

> [!WARNING]
> $\color{gold}{\textbf{A public database endpoint}}$
>
> I gave Cloud SQL a public IP. My allow-list helps, but the public endpoint still increases the attack surface and leaves me relying on extra network controls.
>
> **For production, I'll** use private IP through Private Service Access.

> [!WARNING]
> $\color{gold}{\textbf{Unencrypted connections allowed}}$
>
> I set `ssl_mode = "ALLOW_UNENCRYPTED_AND_ENCRYPTED"`, so clients can connect without TLS. That's risky over a public endpoint.
>
> **For production, I'll** require encrypted connections, set up certificates or TLS checks, and make sure the app's database client uses TLS.

### Tooling MIG

`depends_on` ensures the database, user and NAT exist before the servers start.

![](./images/9.jpg) 

```hcl
resource "google_compute_region_instance_group_manager" "tooling_mig" {
  name               = "nexus-tooling-mig"
  region             = var.region
  base_instance_name = "nexus-tooling"

  distribution_policy_zones = [
    "africa-south1-a",
    "africa-south1-b"
  ]

  depends_on = [
    google_sql_database.tooling_database,
    google_sql_user.tooling_app,
    google_compute_router_nat.nexus_nat
  ]

  version {
    instance_template = google_compute_instance_template.tooling_template.id
  }

  named_port {
    name = "http"
    port = 80
  }

  auto_healing_policies {
    health_check      = google_compute_health_check.tooling_health_check.id
    initial_delay_sec = 300
  }

  update_policy {
    type                  = "PROACTIVE"
    minimal_action        = "REPLACE"
    max_surge_fixed       = 2
    max_unavailable_fixed = 0
    replacement_method    = "SUBSTITUTE"
  }

  target_size = 2
}
```

---

## 9. Internal Load Balancer Modules

WordPress and Tooling need nearly identical internal load balancers, so each is packaged as a module (`wp-internal-lb/` and `tooling-internal-lb/`) with the same file layout:

![](./images/10.jpg) 

---

![](./images/11.jpg) 

---

| File | Purpose |
|---|---|
| `variables.tf` | Module inputs |
| `ip.tf` | Reserved internal IP |
| `health_check.tf` | Regional health check on port 80 at `/health` |
| `backend.tf` | `INTERNAL_MANAGED` backend service for the MIG |
| `url_map.tf` | Backend routing |
| `target_proxy.tf` | Regional HTTP proxy |
| `forwarding_rule.tf` | Forwarding rule on port 80 |
| `outputs.tf` | Internal IP output |

The WordPress module takes four inputs. The Tooling module is the same, with `tooling_mig` in place of `wordpress_mig`.



```hcl
variable "region" {
  description = "GCP region for the WordPress internal load balancer"
  type        = string
}

variable "network" {
  description = "VPC network ID"
  type        = string
}

variable "subnet" {
  description = "Private application subnet ID"
  type        = string
}

variable "wordpress_mig" {
  description = "Instance group managed by the WordPress MIG"
  type        = string
}

output "wordpress_internal_ip" {
  description = "Private IP address of the WordPress internal load balancer"
  value       = google_compute_address.wordpress_lb_ip.address
}
```

`main.tf` calls both modules:

```hcl
module "wordpress_internal_lb" {
  source = "./wp-internal-lb"

  region        = var.region
  network       = google_compute_network.nexus_vpc.id
  subnet        = google_compute_subnetwork.subnets[2].id
  wordpress_mig = google_compute_region_instance_group_manager.wordpress_mig.instance_group
}

module "tooling_internal_lb" {
  source = "./tooling-internal-lb"

  region      = var.region
  network     = google_compute_network.nexus_vpc.id
  subnet      = google_compute_subnetwork.subnets[2].id
  tooling_mig = google_compute_region_instance_group_manager.tooling_mig.instance_group
}
```
![](./images/12.jpg) 

The reserved addresses are `10.20.3.9` (WordPress) and `10.20.3.10` (Tooling).

---

## 10. Confirming Both URLs

With the infrastructure deployed, I opened both sites in a browser to confirm that each one loads through the load balancer.

### WordPress

**URL:** `http://nuelrl.site`

![WordPress site loading in the browser](./images/16.jpg)

### Tooling

**URL:** `http://tooling.nuelrl.site`

![Tooling site loading in the browser](./images/17.jpg)

---

## 11. Git Hygiene and Workflow

`.gitignore` keeps working files, state and variable files out of the repository:

```gitignore
# Terraform working directory
.terraform/

# Terraform state files
*.tfstate
*.tfstate.*

# Variable files (may contain sensitive values)
*tfvars
```

I committed `.terraform.lock.hcl` so that others get the same provider versions.

For each change, I ran the following and reviewed the plan before applying:

```powershell
terraform init              # set up providers and the backend
terraform fmt -recursive    # format all files, including modules
terraform validate          # check the configuration
terraform plan              # preview changes
terraform apply             # confirm and apply
terraform output            # show values such as IPs
terraform state list        # list tracked resources
```

---

## 12. Challenges and Lessons

### Instance template still in use

Terraform tried to delete an old template that the MIG was still using:

```text
already being used by ... instanceGroupManagers/nexus-app-mig
```

Adding `create_before_destroy = true` let the group move to the new template before the old one was removed.

**Lesson:** Google Cloud can reject a deletion that appears valid in Terraform's plan!!!.

### Unexpected replacements

A plan showed:

```text
+/- create replacement and then destroy
google_compute_instance_template.app_template must be replaced
```

This is expected for immutable templates.

**Lesson:** check whether each resource will be created, updated, destroyed or replaced before applying.

### Private servers and the database

The Tooling servers needed to reach Cloud SQL's public IP. Adding the static NAT IP to the authorised networks solved this.

**Lesson:** a public service sees the NAT address, not the server's private address.

### Database client options

The MariaDB client rejected `--ssl-mode=DISABLED`, so I used its own option:

```bash
mysql --skip-ssl -h <cloud-sql-ip> -u tooling_app -p tooling
```

**Lesson:** MySQL-compatible clients do not all accept the same options.

### Health checks

I pointed the Tooling health check at `/health` and allowed Google's health check ranges through the firewall, after which the group reported healthy.

**Lesson:** the path, port, firewall and application startup must all agree.

### Shared storage quota

WordPress servers need shared storage for files and uploads. Filestore, Google's managed NFS service, was blocked by a quota or regional availability limit, so I set up an NFS server by hand.

> [!WARNING]
> $\color{gold}{\textbf{One hand-built NFS server}}$
>
> I'm relying on a single NFS server, so it's a single point of failure. If it goes down, the servers using it can lose their files, and I have to maintain and recover it myself.
>
> **For production, I'll** use Filestore once quota and region allow, or build redundant NFS with monitoring and recovery steps.

**Lesson:** automation does not remove quotas or regional limits, and workarounds carry trade-offs.
---

## Conclusion

This project showed me that Infrastructure as Code is more than copying console steps into Terraform. A configuration that passes `validate` is not necessarily successful: resources must be created in the right order, connected correctly and checked after deployment.

Compared with the manual build, the Terraform version is much easier to repeat, and it gave me a clearer view of how the components fit together and where the setup is still weak.

---

**Project repository:** [Terraform GCP Project](https://github.com/NUELRL/terraform-gcp)

**Previous walkthrough:** [Part 1 — Terraform Setup](../project-16/Readme.md)

**Original manual deployment:** [Task 15](../project-15/Readme.md)