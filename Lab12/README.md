```mermaid
---
config:
  layout: dagre
  flowchart:
    nodeSpacing: 18
    rankSpacing: 24
---
flowchart LR
    subgraph Build["1. GitHub ir Docker"]
        direction TB
        Git["VS Code<br/>Git / GitHub"]
        Actions["GitHub Actions<br/>Docker Build<br/>v1 → v2"]
        GHCR[("GHCR<br/>Public images")]
        Git --> Actions --> GHCR
    end

    subgraph Azure["2. Azure infrastruktūra"]
        direction TB
        Bicep["Bicep + Azure CLI"]
        ACR[("Azure Container<br/>Registry (ACR)<br/>v1 · v2")]
        AKS["Azure Kubernetes<br/>Service (AKS)<br/>Control Plane · Node Pool"]
        Bicep --> ACR
        Bicep --> AKS
        ACR -->|Image pull| AKS
    end

    subgraph Apps["3. Aplikacijos valdymas"]
        direction TB
        Kubectl["kubectl · lab12<br/>Deployment · Service<br/>HPA"]
        Helm["Helm<br/>Install · Upgrade<br/>Rollback"]
        DEV["DEV<br/>ClusterIP"]
        PROD["PROD<br/>LoadBalancer"]
        Kubectl --> Helm
        Helm --> DEV & PROD
    end

    Build -->|GHCR → ACR| Azure
    Azure --> Apps

    style Git fill:#e1bee7,stroke:#6a1b9a,color:#222
    style Actions fill:#ffe082,stroke:#ef6c00,color:#222
    style GHCR fill:#ffe082,stroke:#ef6c00,color:#222
    style Bicep fill:#b3e5fc,stroke:#0277bd,color:#222
    style ACR fill:#b3e5fc,stroke:#0277bd,color:#222
    style AKS fill:#b3e5fc,stroke:#0277bd,color:#222
    style Kubectl fill:#c8e6c9,stroke:#2e7d32,color:#222
    style Helm fill:#c8e6c9,stroke:#2e7d32,color:#222
    style DEV fill:#dbeafe,stroke:#2563eb,color:#222
    style PROD fill:#ccfbf1,stroke:#0f766e,color:#222
```
