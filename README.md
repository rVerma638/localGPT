# localGPT

A personal AI assistant for macOS. Assign work through chat, close the window and come back to a report with sources or a clear reason the task stopped.

**Design archive · 14 December 2026.** No application has been built or tested in this repository. The Mac hosts the interface, scheduler, records and tools. Initial model calls use OpenAI or Amazon Bedrock. Cloud inference sends authorized context off the device and requires connectivity. Local inference through an API is a later option.

## Start here

1. [Research and decisions](docs/research.md) compares Codex, Claude, Goose and other foundations. It separates product requirements from engineering recommendations.
2. [Engineering blueprint](docs/blueprint.md) describes the service contracts, task lifecycle, identity, encryption, retrieval, provider behavior and release tests.
3. [Development plan and local handoff](docs/handoff.md) gives the first workflow, responsibilities, evidence to collect and unresolved choices.

## First milestone

Schedule a weekly digest from two synthetic notes. With the desktop window closed, the Mac should create one local report, cite the right source and show its cost. A duplicate trigger or restart must not create a second copy.

For a new Codex session, open a local checkout of this repository on the Mac and start with the handoff. This public repository is for project materials. Keep personal documents, credentials, databases, logs and recovery material outside the checkout.
