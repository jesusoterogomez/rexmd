# Mermaid

A valid diagram:

```mermaid
flowchart LR
  A --> B
```

Invalid syntax:

```mermaid
flowchart LR
  A -->
```

An unknown diagram type:

```mermaid
notARealDiagram
  foo --> bar
```

An empty block:

```mermaid
```

Directives the viewer refuses:

```mermaid
%%{init: {"securityLevel": "loose"}}%%
flowchart LR
  A[<img src="https://example.com/x.png">] --> B
  click A "https://example.com"
```
