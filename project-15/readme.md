# Multi-Tier Cloud Infrastructure on Google Cloud Platform

![Google Cloud](https://img.shields.io/badge/Google%20Cloud-4285F4?style=for-the-badge&logo=googlecloud&logoColor=white)
![Cloud SQL](https://img.shields.io/badge/Cloud%20SQL-MySQL-4479A1?style=for-the-badge&logo=mysql&logoColor=white)
![Nginx](https://img.shields.io/badge/Nginx-009639?style=for-the-badge&logo=nginx&logoColor=white)
![Apache](https://img.shields.io/badge/Apache-D22128?style=for-the-badge&logo=apache&logoColor=white)
![PHP](https://img.shields.io/badge/PHP-777BB4?style=for-the-badge&logo=php&logoColor=white)
![WordPress](https://img.shields.io/badge/WordPress-21759B?style=for-the-badge&logo=wordpress&logoColor=white)
![Debian](https://img.shields.io/badge/Debian-A81D33?style=for-the-badge&logo=debian&logoColor=white)
![Ubuntu](https://img.shields.io/badge/Ubuntu-E95420?style=for-the-badge&logo=ubuntu&logoColor=white)
![Linux](https://img.shields.io/badge/Linux-FCC624?style=for-the-badge&logo=linux&logoColor=black)

---

## Overview

In this project, I took a multi-tier web setup that was originally built for AWS and rebuilt it on Google Cloud Platform (GCP). Two websites, **WordPress** and **Tooling**, sit behind one public entry point. Traffic goes through a load balancer, then a reverse proxy, then a second layer of load balancers, and finally reaches the app servers. The apps talk to a managed MySQL database.

I did not want to just launch two websites on two servers. I wanted to understand how every piece fits together: how traffic travels, how private servers reach the internet, how load balancing works, and how to fix things when they break.

That is how real companies run their websites. Nobody is allowed to walk straight into the back rooms from the street, one server breaking does not close the mall, and adding more cashiers is easy when business gets busy. By building it myself, I learned why each piece is there and what goes wrong when one of them is missing.

### What I did 

1. Build a custom VPC with public, private app, and data subnets.
2. Set up safe access to private virtual machines.
3. Give private machines a way out to the internet.
4. Deploy separate WordPress and Tooling app tiers.
5. Add internal load balancers for both apps.
6. Deploy an Nginx reverse-proxy tier.
7. Set up a global external Application Load Balancer.
8. Connect the apps to a managed MySQL database.
9. Set up DNS and prepare HTTPS.
10. Add shared storage for app files.
11. Learn how AWS and GCP services compare.

---

## Architecture

Here is how a request travels from a visitor to the app:

![](./images/image.png)
### Routes

- **WordPress:** `nuelrl.site` and `www.nuelrl.site` → External LB → Nginx → WordPress Internal LB → WordPress MIG
- **Tooling:** `tooling.nuelrl.site` → External LB → Nginx → Tooling Internal LB → Tooling MIG

### AWS to GCP: what matched what

| AWS | GCP |
|---|---|
| VPC | VPC Network |
| Public/private subnets | Custom VPC subnets |
| Internet Gateway | Default internet gateway route |
| NAT Gateway | Cloud NAT |
| EC2 | Compute Engine VM |
| Auto Scaling Group | Managed Instance Group (MIG) |
| Application Load Balancer | Application Load Balancer |
| Route 53 | Cloud DNS |
| RDS MySQL | Cloud SQL for MySQL |
| EFS | Filestore (planned), then self-managed NFS after a quota issue |
| Bastion host | Compute Engine bastion VM |
| ACM | Google-managed SSL certificate |

One thing I learned early: matching services do not work the same way. I could not just copy AWS steps. I had to understand how GCP does each thing.

> **Note:** In this README I replaced a few real IP addresses (bastion, Cloud SQL, and NAT) with placeholders, since this is a public write-up.

---

## Phase 1: Set Up the GCP Environment

- **Region:** `africa-south1`
- **Zones:** `africa-south1-a` and `africa-south1-b`

I picked `africa-south1` so the servers sit closer to my audience. I also used the Google Cloud Console instead of `gcloud` commands. Clicking through every setting helped me see how GCP organizes its resources.

*I like to Decide on the project, region, and network design before creating anything because, These choices affect cost, speed, and what you are allowed to build.*
---

## Phase 2: Build the Network

### The VPC

I created a custom VPC called `nexus-vpc`. Instead of putting everything in one big subnet, I split it by purpose.

### The subnets

| Subnet | Range | Purpose |
|---|---|---|
| `public-subnet-a` | `10.10.1.0/24` | Public-facing resources and bastion |
| `public-subnet-b` | `10.10.2.0/24` | Public-facing resources, other zone |
| `private-app-subnet-a` | `10.10.3.0/24` | Private app servers |
| `private-app-subnet-b` | `10.10.4.0/24` | Private app servers, other zone |
| Data subnet A | `10.10.5.0/24` | Reserved for the data tier |
| `data-subnet-b` | `10.10.6.0/24` | Reserved for the data tier |

I also made a **proxy-only subnet**:

- Name: `nexus-proxy-only-subnet`
- Range: `10.10.8.0/23`

GCP's internal load balancers use Google-managed proxies, and those proxies need their own subnet. It is not a place to put app servers.

![](./images/1.jpg)


---

## Phase 3: Give Private Servers a Way Out

### Cloud Router and Cloud NAT

I created `nexus-cloud-router` and `nexus-cloud-nat`, and pointed NAT at both private app subnets. Now private servers can download packages and updates without having public IP addresses.

![](./images/2.jpg)

![](./images/3.jpg)

### Setback: private servers could not reach the internet

My first Tooling deployment failed during startup because the VM could not download what it needed. The problem was where I had placed it. It was not in the private network, and it did not have a working NAT path.

Here is how I handled it:

1. Checked the VM's network settings.
2. Looked at the subnet and external IP.
3. Checked the NAT setup.
4. Realised the placement did not match the private design I wanted.
5. Deleted the broken Tooling MIG and rebuilt it in the private app network.

I could have given the servers public IPs to make it work. That would have been a shortcut that broke the design. Fixing the placement and NAT was the better answer.

### Moving NAT to a fixed IP

At first, NAT picked its own IP. Later I reserved a static one, `nexus-cloud-nat-ip` , and switched NAT to use it. I did this so I could add one predictable address to Cloud SQL's allowed networks.


![](./images/32.jpg)
---

## Phase 4: Safe Access to Private Servers

### Bastion hosts instead of IAP

I first tried Identity-Aware Proxy (IAP) for SSH, but I ran into permission and policy problems. Rather than get stuck, I switched to normal bastion hosts:

- `nexus-bastion-a`
- `nexus-bastion-b`


They sit in the public subnets. The app servers stay private.

![](./images/14.jpg)


To keep SSH locked down, I did not open port 22 to everyone. I used network tags instead: the bastions carry `nexus-bastion-ssh` and the private servers carry `nexus-private-ssh`. The idea is that firewall rules can say exactly who may SSH into what, so private servers are only managed through the bastions and never straight from the internet.


### SSH keys

I made an Ed25519 key pair on my Windows machine with PowerShell:

```powershell
ssh-keygen -t ed25519 -f .\nexus-bastion
```

The private key stays on my computer. Only the public key goes on the VMs.

![](./images/6.jpg)

### Connecting through the bastion

I used SSH's jump-host option to reach private servers:

```powershell
ssh -i "$env:USERPROFILE\.ssh\nexus-bastion" -J user@<bastion-public-ip> user@PRIVATE_IP
```
![](./images/7.jpg)
---

## Phase 5: The WordPress Tier

### Test on one VM first

Before building the full setup, I tried WordPress on one test server, `nexus-wordpress-test` (Ubuntu 24.04, in `private-app-subnet-a`) first so to confirm the shell scripts.Then the script installed the web server, PHP, and the WordPress files. Then I checked everything:

```bash
sudo systemctl status apache2
php -v
ls -la /var/www/html/
curl -I http://localhost
sudo tail -n 50 /var/log/nexus-wordpress-setup.log
```

### Instance template

I created `nexus-wordpress-template` with:

- Ubuntu 24.04 and `e2-micro`
- 10 GB balanced boot disk
- `nexus-vpc` and `private-app-subnet-a`
- No external IP
- WordPress and private SSH network tags

![](./images/8.jpg)

### Managed Instance Group

I created `nexus-wordpress-mig` with two instances across zones A and B. A MIG treats the servers as one group built from one template, instead of treating each VM as its own special case.

![](./images/9.jpg)

### Internal load balancer


- Load balancer: `nexus-wordpress-lb` (internal address `10.10.3.9`)

![](./images/10.jpg)

- Backend: `nexus-wordpress-backend`
- Health check: `nexus-wordpress-regional-health-check` (HTTP, port 80)

![](./images/11.jpg)

**Firewall rules for this tier**

Creating the load balancer is not enough. The firewall has to let the right traffic in, so I added two rules:

| Rule | Source | Port | Target | Why it is needed |
|---|---|---|---|---|
| `nexus-allow-wordpress-health-checks` | `35.191.0.0/16`, `130.211.0.0/22` (Google health checkers) | TCP `80` | WordPress instances | Without it, the health check cannot reach the servers and every backend looks sick |
| `nexus-allow-proxy-to-wordpress` | `10.10.8.0/23` (the proxy-only subnet) | TCP `80` | tag `nexus-wordpress` | Lets the internal load balancer's proxies forward requests to WordPress |

This is where the proxy-only subnet from Phase 2 earns its place. The internal load balancer's traffic arrives from that range, so that is the range the rule allows.

### Setback: WordPress was not fully set up

When I tested the route, WordPress redirected me to `/wp-admin/setup-config.php`. So the server and files were working, but WordPress still needed its database details and first-time setup.

---

## Phase 6: Set Up the Tooling Server by Hand First

*This phase is the one I am proudest of. I did not jump straight to automation. I first built Tooling by hand on a single VM so I could see what the app really needed.*

### Prepare the VM

I used a standalone Debian 13 VM and installed:

- Apache
- PHP and the extensions the app needs
- Git
- The right folders and file permissions

### Get the app

I cloned the Tooling code from `https://github.com/NUELRL/tooling` into `/opt/tooling`, and placed the web files in `/var/www/html`. Keeping the source folder apart from the folder Apache serves helped me see the difference between the two.

### The database surprise

The Tooling app was built for Kubernetes, so it expected a database host named:

```php
mysql.tooling.svc.cluster.local
```

That hostname only exists inside a Kubernetes cluster. On Compute Engine, it could not resolve to the database. So I updated the application's database connection in `functions.php` to use Cloud SQL:

- **Host:** Cloud SQL public IP
- **Database:** `tooling`
- **User:** `tooling_app`
- **Port:** `3306`
- **SSL:** Enabled to encrypt communication between the application and database.

![](./images/12.jpg)

**Security consideration:** During development, the database credentials were stored directly in `functions.php` for simplicity. However, hardcoding passwords in application source code is a security risk because anyone with access to the file or repository could potentially obtain the credentials. In a production environment, I would use **Google Cloud Secret Manager** to securely store and retrieve database credentials, assign access through a dedicated service account with least-privilege permissions, and avoid exposing secrets in source code, startup scripts, or version control. I would also rotate any credentials used during development before production deployment.


### Apache setup and testing

I made an Apache virtual host for `tooling.nuelrl.site`, turned on rewrite support, and ran the config test, which returned `Syntax OK`.

Then I tested locally:

```bash
curl -I http://localhost/login.php   # 200 OK
curl -I http://localhost/            # redirect to login (expected)
```
![](./images/13.jpg)

### Why I did it by hand first

Doing it manually showed me:

1. Which packages the app needed.
2. Where the code had to go.
3. How Apache served it.
4. Which file held the database settings.
5. Why the old Kubernetes hostname had to go.
6. How to build the virtual host.
7. How to test the app without the load balancer.

If I had started with a startup script, I would not have known what to fix when the MIG failed.

**Do it by hand first, then automate what you understand.**

---

## Phase 7: Automate the Tooling Deployment

### Startup script

I turned my manual steps into a startup script that:

- Installs Apache, PHP, and the extensions
- Pulls the Tooling repo
- Puts the files in Apache's folder
- Updates the database settings
- Creates the Apache virtual host
- Turns on the right modules
- Restarts Apache
- Writes everything to `/var/log/nexus-tooling-setup.log`

[Click here to see the script](toolingscript.bash)

I tested it on a separate Debian VM. The log showed the clone, Apache config, and app setup all worked, and the config test said `Syntax OK`.

### Template and MIG

- Template: `nexus-tooling-template-20261209-213352` (Debian 13 with the startup script)
![](./images/15.jpg)

- MIG: `tooling-mig-1`, two instances across `africa-south1-a` and `africa-south1-b`, private, with no external IP
![](./images/15.jpg)

### Setback: the first Tooling MIG failed

The first MIG did not match my private network and NAT setup, so the startup script could not download things. Instead of patching a wrong design, I deleted it and rebuilt it correctly.

**Lesson:** A perfect script can still fail if the network under it is wrong.

### Tooling internal load balancer

- Load balancer: `nexus-tooling-lb` (internal address `10.10.3.10`)
- Backend: `nexus-tooling-backend`
- Health check: `nexus-tooling-health-check`
![](./images/16.jpg)
![](./images/17.jpg)

My first health check used a bad path. I changed it to `/login.php`, which returns a healthy response, and then the internal load balancer returned `200`.

![](./images/16.jpg)

**Firewall rules for this tier**

Tooling needed the same two kinds of rules as WordPress, each aimed at the Tooling instances:

| Rule | Source | Port | Target | Why it is needed |
|---|---|---|---|---|
| `nexus-allow-tooling-health-checks` | `35.191.0.0/16`, `130.211.0.0/22` | TCP `80` | Tooling instances | Lets Google's health checkers reach the app |
| `nexus-allow-proxy-to-tooling` | `10.10.8.0/23` | TCP `80` | tag `nexus-tooling` | Lets the load balancer proxies forward HTTP requests to Tooling |

**Lesson:** Health checks must point at a page that really answers "I'm healthy".

---

## Phase 8: The Nginx Reverse Proxy

### Template and MIG

- Template: `nexus-nginx-private-template`
![](./images/19.jpg)

- MIG: `nexus-nginx-proxy-mig` (two private instances)
![](./images/20.jpg)

The external load balancer is the front door. Nginx reads the site name and decides where to send each request.

### Nginx config

I logged in through the bastion and edited `/etc/nginx/sites-available/nexus-reverse-proxy`. I turned it on and removed the default site. It handles three names:

1. `nuelrl.site` and 2. `www.nuelrl.site` → `10.10.3.9:80` (WordPress)
3. `tooling.nuelrl.site` → `10.10.3.10:80` (Tooling)

It also passes along the original host name and the visitor's IP.

### Health endpoint

I added `/health` that just returns `healthy`, so the external load balancer has something simple to check:

![](./images/21.jpg)

```bash
sudo nginx -t
sudo systemctl reload nginx
```

### Testing the routing

I sent requests with a fake host name to check where they land:

```bash
curl -I -H "Host: nuelrl.site" http://localhost/
curl -I -H "Host: www.nuelrl.site" http://localhost/
curl -I -H "Host: tooling.nuelrl.site" http://localhost/login.php
```

WordPress reached its setup page and Tooling returned `200`. Routing worked.

![](./images/22.jpg)

### Setback: wrong health check

At one point my health check used TCP instead of HTTP. I fixed it to HTTP on port 80 with the `/health` path, and made sure the firewall target tags matched the real Nginx servers.

The firewall side of this was the rule `nexus-allow-health-check`:

| Setting | Configuration |
|---|---|
| Direction | Ingress |
| Source ranges | `35.191.0.0/16`, `130.211.0.0/22` (Google's health check ranges) |
| Protocol and port | TCP `80` |
| Target | The Nginx proxy instances, using their network tag |

If the tag on the rule does not match the tag on the instances, the rule quietly does nothing and the load balancer marks the backends unhealthy.

**Lesson:** Health checks need three things to agree: the page must answer, the protocol/port/path must match, and the firewall must let the checker in.

### One thing to fix later

I set up Nginx by hand on the running servers. If a new server is created from the unchanged template, it will not have that config. For real production, that config belongs in the template's startup script or a custom image.

---

## Phase 9: External Load Balancer and DNS

### External load balancer

- Load balancer: `nexus-external-alb`
- Backend: `nexus-nginx-backend`
- Reserved global IP: `nexus-external-alb-ip` = `136.81.138.29`

![](./images/23.jpg)

### Cloud DNS

I made a public zone, `nuelrl-public-zone`. My domain is registered at Namecheap, so I pointed its nameservers to Google's Cloud DNS. Then I added A records:

![](./images/24.jpg)


| Record | Points to |
|---|---|
| `nuelrl.site` | `136.81.138.29` |
| `www.nuelrl.site` | `136.81.138.29` |
| `tooling.nuelrl.site` | `136.81.138.29` |

![](./images/25.jpg)


TTL is 300 seconds. All three names land on one load balancer, and Nginx handles the rest.

### SSL certificate

![](./images/26.jpg)


I created a Google-managed certificate, `nuelrl-ssl-cert`, to cover all three names. When I last checked, it was still **provisioning**.

![](./images/27.jpg)

---

## Phase 10: Shared Storage

### Filestore first

The AWS version used EFS. The closest GCP match is Filestore, so I tried to create `nexus-shared-filestore`.

### Setback: quota

Filestore failed with a quota error in `africa-south1`. There was not enough quota for the size I picked.

![](./images/28.jpg)


### The options I looked at

1. **Filestore:** managed NFS, Google runs the server for you.
2. **Cloud Storage:** object storage, good for files but not a drop-in replacement for a normal shared filesystem.
3. **Self-managed NFS:** a VM acting as an NFS server with its own disk.

I chose self-managed NFS because it kept the shared-filesystem idea alive despite the quota.

### The NFS design

- VM: `nexus-nfs-server` (Ubuntu 24.04, `e2-small`, `africa-south1-a`, private, no external IP)
- Data disk: `nexus-nfs-data-disk`
- Shared folder: `/srv/nfs/wordpress`
- Firewall rule: `nexus-allow-nfs`, TCP 2049 from `10.10.3.0/24` and `10.10.4.0/24`, target tag `nexus-nfs-server`

The database stays in Cloud SQL. NFS is for WordPress files that must match across servers, like uploads, themes, and plugins.

The `nexus-allow-nfs` rule only allows the two private app subnets to reach the NFS server on port `2049`. The storage server is never exposed to the public internet, and nothing outside the app tier can mount it.

---

## Results

Both websites are live behind the same load balancer IP. I used `http` links because the SSL certificate was still provisioning when I last checked.

### Tooling site

Became live at *http://tooling.nuelrl.site*
![](./images/30.jpg)
![](./images/31.jpg)



The Tooling login page loading in a browser means a request made it through the whole chain: Cloud DNS, the external load balancer, Nginx, the Tooling internal load balancer, and finally a Tooling server in the private network.

### WordPress site

Became live at *http://nuelrl.site*

![](./images/29.jpg)


This one takes the same front door but Nginx sends it to the WordPress internal load balancer instead. Two different sites on two different hostnames, one public IP, and Nginx deciding where each request goes.

---

## Setbacks at a Glance

| Setback | What happened | What I did | Lesson |
|---|---|---|---|
| IAP trouble | SSH through IAP hit permission and policy issues | Used bastion hosts | Know the trade-offs of each access method |
| No internet on private VMs | Startup scripts could not download things | Fixed subnet placement and NAT | Private VMs need a working way out |
| Cloud SQL timeout | The test VM's IP was not allowed | Added the VM IP, then the NAT IP | Passwords alone do not open a path |
| Tooling MIG failed | It did not match the private network and NAT | Deleted and rebuilt it | Fix the base, not the symptoms |
| WordPress setup redirect | Files worked, setup was unfinished | Saw the gap between "up" and "ready" | A response is not the same as a working app |
| Bad health check | Load balancer could not tell backends were healthy | Fixed protocol, port, path, and firewall tags | Health checks and firewalls must agree |
| Manual Nginx config | New MIG servers would not have it | Noted it should move into the template | Templates should recreate the full setup |
| Filestore quota | Managed NFS could not be created | Chose self-managed NFS | Plan around quotas and cost |
---

## How I Think When Something Breaks

A few habits helped me through this project:

1. **I learn the design before clicking buttons.** I matched each AWS piece to its GCP match so I knew why it was there.
2. **I keep the network separated.** Public, private app, and data tiers have different needs, so they live apart.
3. **I switch plans when blocked.** IAP did not work, so I used bastions. Filestore hit a quota, so I used NFS. The goal stayed the same; the method changed.
4. **I test on one server first.** I proved things on a standalone VM before building a MIG.
5. **I treat errors as clues.** When something failed, I followed the same loop: find what failed, find what it depends on, check its settings and connection, change the smallest thing, test again.

---

## What I Learned

### Networking
- A VPC is the base of everything.
- Where you place a server affects both safety and connectivity.
- A private IP does not give you internet by default. Cloud NAT does.
- Firewall rules control which tier can talk to which. I only opened the exact ports each tier needs and nothing more (least privilege).
- Firewall rules match on network tags, so a typo or a missing tag means the rule silently does nothing.
- Public services see the NAT's IP, not the VM's private one.

### Load balancing
- External and internal load balancers do different jobs.
- A reverse proxy and a load balancer are related, but not the same thing.
- Health checks must hit a page that answers properly, and the firewall must allow them in.

### Compute Engine
- Instance templates make servers repeatable.
- A MIG manages many servers as one group.
- Changing a running server by hand does **not** change its template.
- Startup scripts need a working network to download things.
- Sometimes rebuilding is better than repairing a wrong setup.

### Automation
- Do it by hand first so you know what you are automating.
- Moving an app often means changing its settings, like the Kubernetes database hostname.
- Always read the setup logs.

### Databases
- Cloud SQL's allowed networks decide who can connect.
- Users and permissions are a separate thing from network access.
- A database can be reachable but still fail because of credentials or config.

### Shared storage
- Filestore is managed NFS. Self-managed NFS means I look after the server, disk, exports, and security.
- One NFS server is a single point of failure.

### Security
- Private servers do not need public IPs just to download packages.
- Keep SSH private keys safe and firewall rules narrow. Use network tags and specific source ranges instead of opening ports to everyone.
- Do not leave secrets in startup scripts for production. Rotate them.
- Verify a deployment instead of trusting a green status light.

---

## What I Would Improve for Production

1. **High availability:** Cloud SQL was single-zone. Production should look at regional HA.
2. **NFS availability:** One NFS server can take everything down. It needs a recovery plan or a managed service.
3. **Configuration:** Move hand-made Nginx and app config into templates or a config tool.
4. **Database security:** Rotate any exposed dev credentials, tighten access, and use a proper secrets manager.
5. **HTTPS:** Confirm the certificate is active, attached, and redirecting HTTP to HTTPS.
6. **Monitoring:** Add alerts for instance health, load balancers, database connections, disk space, and app errors.
7. **Backups:** Set up and test recovery for Cloud SQL and the NFS disk.
8. **Cost control:** Review disks, VM sizes, load balancer, NAT, and storage costs.

---

## Final Reflection

The biggest lesson was that cloud engineering is about **dependencies**, not just knowing which service to click.

A VM can be running and still unable to download packages. A web server can return `200` while the app is unfinished. A load balancer can exist and still think every backend is sick. A database can have the right password and still turn you away because the IP is not allowed.

Each time, the visible error was not the real cause. I had to look at what the broken part depended on.

I also learned that automation works best on a process you already understand. Setting up Tooling by hand first made the startup script make sense, and it made the MIG repeatable.

And I learned that a design can bend without breaking. I started from an AWS plan, moved it to GCP, hit permission and quota walls, and still kept the main goals.

**My biggest takeaway:** A cloud setup is only as reliable as the connections between its parts. Understanding those connections is what turns launching resources into real cloud engineering.

---


## Project Outcome

I built a multi-tier GCP setup with separate app tiers, internal and external load balancing, private networking, Cloud NAT, Cloud SQL, DNS, and Nginx routing. I set up the Tooling app by hand on a standalone Debian VM first, then automated it with a startup script and deployed it through a Managed Instance Group. When Filestore hit a quota wall, I switched the shared storage plan to self-managed NFS. 