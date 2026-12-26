# What the studio has to do

The requirements that azarga is built and checked against, for whoever changes it. How it meets them is in [studio/README.md](../../studio/README.md), and
why it is built so in the [decision records](../adr).

## 1. Specialists and routing

- Research, product planning, engineering, game development, independent QA, review and release are separate roles. A step goes to the role, the
  provider and the model that fit it, by the task, the platform, the tools it needs, what was measured and what is left of the plan.
- Each role has typed inputs and outputs, its own tools and acceptance criteria. Workflow state, permissions, approvals and everything that leaves the Mac
  are decided by code and never by a model.
- Work survives a restart: checkpoints, bounded retries, and leases on repositories and devices that expire.

## 2. Tools and knowledge

- Agents get their tools over MCP, only those of their role and their project.
- Requirements, research, decisions, earlier failures and test evidence are searchable for each project. No project finds anything of another. A shared
  collection holds approved sources such as Apple's documentation.
- The owner can see the status and answer from a phone. Workflow state and approvals stay in the studio.

## 3. Several projects and the plan

- A queue, a status view, and pause, resume and cancel for each project and for all. Every project has its own repository and its own conversation.
- The use of Claude and Codex plans is read only in ways that the providers support. Each reading says whether it was reported, estimated, entered by hand,
  old or not available.
- A part of the plan stays reserved for the owner. When a provider is limited, work is saved and goes on with another one, or after the reset.
- Nothing that costs extra runs without a yes.

## 4. Market research and decisions

- Before a new product or a large feature: competitors, prices and reviews, with sources and dates. Evidence and guesses are kept apart.
- Decisions about product, technology and release are recorded with their reasons and with what would reopen them.

## 5. Building and testing on Apple devices

- Builds for iOS, iPadOS and macOS with the stable Xcode. Tests run on the Mac, in the simulator and on connected devices, and the record says which.
- Faults are reproduced, repaired with a small change, and tested again. Retries are limited, and other projects go on when a device is missing.
- Each product has its own gates for accessibility, screen sizes, performance and stored data.

## 6. Release, watch, recover

- Signing, upload, submission and release are configured for each project. An approval holds for one build with its store text.
- A manifest names the commit, the build, the SDK, the tested systems and the open points. When an upload ends without a clear result, the studio asks the
  service before it tries again.
- After a release, crashes and feedback can become work.

## 7. Interruptions

- A message is sent when a decision blocks the work, a release needs a yes or a failure needs a person. It says what is recommended and what waiting costs.
- What is not urgent is collected. Reversible defaults keep other work going.

## 8. Proof

- Two projects at the same time, a real failure from diagnosis to retest, a search that finds nothing across projects, a run overnight with a restart, a
  lost device, a limited provider and an unclear upload: each has a test or a recorded run. What was simulated is called simulated.
