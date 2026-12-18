
## Cloud-Native Task Manager (FastAPI, Docker, Kubernetes & AWS)

A production-ready, three-tier task management application built to demonstrate end-to-end backend engineering, containerization, local Kubernetes orchestration, Infrastructure as Code (Terraform), and AWS cloud deployment.

## Cloud Architecture (AWS Production Setup)

[ User Browser ]
       |
       +---> (1) Static Website (HTML / CSS / JS over HTTPS)

       |            |
       |            v
       |     [ Amazon CloudFront CDN ]  (Global Edge Cache + SSL/TLS)

       |            |
       |            v  (Origin Access Control - Private Access)
       |     [ Amazon S3 Bucket ]       (index.html, styles.css, app.js)
       |
       +---> (2) REST API Requests (JSON CRUD over HTTPS)
                    |
                    v
             [ Amazon API Gateway ]     (HTTPS Termination + Rate Limiting: 10 req/s)
                    |
                    v  (HTTP Proxy to Public Subnet)
+-----------------------------------------------------------------------------------+

|  AWS VPC: fastapi-prod-vpc (10.0.0.0/16)                                          |
|                                                                                   |
|  +-----------------------------------------------------------------------------+  |
|  | Public Subnet (10.0.1.0/24) - Connected to Internet Gateway                 |  |
|  |                                                                             |  |
|  |  [ EC2 Server (t3.micro) ]  <-- Attached IAM Role for ECR (No Hardcoded Keys)|  |
|  |     |                                                                       |  |
|  |     +--> [ Nginx Container :80 ]  (Reverse Proxy & Round-Robin Load Balancer)|  |
|  |             |                                                               |  |
|  |             +---> [ FastAPI Container 1 :8000 ]  (Async API + /metrics)     |  |
|  |             +---> [ FastAPI Container 2 :8000 ]  (Async API + /metrics)     |  |
|  +-------------------------------------|---------------------------------------+  |
|                                        |  (Async SQL over TCP Port 5432)          |
|  +-------------------------------------v---------------------------------------+  |
|  | Private Subnet (10.0.11.0/24) - Isolated (No Public IP, No Internet Route)  |  |
|  |                                                                             |  |
|  |  [ Amazon RDS PostgreSQL 16 ]  (Firewall: Accepts Port 5432 ONLY from EC2)  |  |
|  +-----------------------------------------------------------------------------+  |
+-----------------------------------------------------------------------------------+


# Step-by-Step End-to-End Request Flow

1. User Loads the Frontend (CloudFront + S3):
	• The user opens the application URL in their browser.
	• Amazon CloudFront serves index.html, styles.css, and app.js over HTTPS from the nearest global edge location.
	• On a cache miss, CloudFront securely fetches the files from a private Amazon S3 bucket using Origin Access Control (OAC)—keeping S3 blocked from direct public access.
2. Browser Triggers API Call (API Gateway):
	• Once app.js loads, it sends HTTPS REST requests (GET, POST, PATCH, DELETE) with an X-API-Key header to Amazon API Gateway.
	• API Gateway terminates HTTPS, enforces edge rate limiting (10 requests/sec with a 20-request burst), and proxies valid requests to the EC2 backend.
3. Reverse Proxy & Load Balancing (Nginx on EC2):
	• Nginx receives incoming traffic on Port 80 inside the Public Subnet and distributes requests evenly (Round-Robin) across two FastAPI Docker containers (api1 and api2) over an isolated internal Docker bridge network.
	• The EC2 server pulls container images from Amazon ECR using an attached IAM Instance Profile Role, avoiding any hardcoded AWS credentials on disk.
4. Database Persistence (Private RDS PostgreSQL):
	• FastAPI validates the request payload via Pydantic, authenticates X-API-Key, and executes non-blocking SQL queries using async SQLAlchemy over Port 5432.
	• Amazon RDS PostgreSQL sits inside a Private Subnet with no public IP address. Chained Security Groups (app-sg -> db-sg) ensure only the FastAPI server can communicate with the database.
5. Observability & Metrics (Prometheus):
	• Each FastAPI replica exposes live request counts, status codes, and latency histograms at /metrics via prometheus-fastapi-instrumentator for real-time debugging and alerting.


## How to Build, Push & Deploy to AWS


Step A: Push Docker Image to Amazon ECR (Cross-Compiled for AWS x86_64)

bash
# 1. Fetch ECR URI and authenticate Docker
REPO_URI=$(aws ecr describe-repositories --repository-names fastapi-tasks --region ap-south-1 --query "repositories[0].repositoryUri" --output text)
aws ecr get-login-password --region ap-south-1 | docker login --username AWS --password-stdin "$REPO_URI"

# 2. Build for linux/amd64 and push to ECR
docker buildx build --platform linux/amd64 -t "$REPO_URI:v2" --push .


Step B: Provision Cloud Infrastructure via Terraform (IaC)

cd terraform
terraform init
terraform validate
terraform plan -var="db_password=SuperSecretDBPass123"

# To spin up the live stack in AWS:
terraform apply -var="db_password=SuperSecretDBPass123" -auto-approve

# To tear down all resources cleanly when finished:
terraform destroy -var="db_password=SuperSecretDBPass123" -auto-approve


## 3. Local Architecture (Kubernetes on Docker Desktop)

Before deploying to AWS, the entire stack runs locally on Kubernetes to validate self-healing, rolling updates, and ingress rate limiting:

[Local Browser :80]
        │
        ▼
┌──────────────────────────────────────────────────────────┐
│  NGINX Ingress Controller (API Gateway)                  │
│  • Rate Limiting: Blocks > 5 req/sec per IP (HTTP 429)   │
└─────────────────────────────┬────────────────────────────┘
                              │
                              ▼
┌──────────────────────────────────────────────────────────┐
│  Service: fastapi-service (ClusterIP Load Balancer)      │
└──────────┬──────────────────┬──────────────────┬─────────┘
           ▼                  ▼                  ▼
    [FastAPI Pod 1]    [FastAPI Pod 2]    [FastAPI Pod 3..6]
           │                  │                  ▲
           └─────────┬────────┘                  │ (CPU > 70%)
                     ▼               ┌───────────┴──────────┐
          [Service: db (ClusterIP)]  │ HorizontalPodAutoscaler│
                     │               └──────────────────────┘
                     ▼
          [PostgreSQL Pod + 1Gi PersistentVolumeClaim]

## How to Run Locally with Kubernetes

1. Build Image & Load into Local Kubernetes
docker build -t fastapi-tasks:v2 .
docker save fastapi-tasks:v2 | docker exec -i desktop-control-plane ctr -n k8s.io images import -

2. Install NGINX Ingress Controller & Apply Manifests
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx
helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx --namespace ingress-nginx --create-namespace

kubectl apply -f k8s/
kubectl get pods,svc,ingress,hpa,pvc

3. Test Load Balancing, Rate Limiting & Self-Healing

# Open UI in browser
open http://localhost

# Verify round-robin load balancing across Pods
for i in {1..6}; do curl -s -I http://localhost/health | grep -i X-Served-By-Container; done

# Trigger Edge Rate Limiting (HTTP 429 after burst)
for i in {1..20}; do curl -s -o /dev/null -w "Req $i: HTTP %{http_code}\n" http://localhost/health; done

# Simulate database crash & verify data survives on PersistentVolumeClaim
kubectl delete pod -l app=postgres



