---
title: "Plan 017 frozen prompts"
doc_type: "reference"
lifecycle: "active"
status: "active"
agent_action: "reference_for_context"
updated: "2026-12-26"
---

# 001: Frozen Prompts For Plan 017 Paired Sessions

Companion artifact for
[Plan 017](../../plans/017_adoption_baseline_and_priority_selection.md) and
[`cards.json`](cards.json).

## Shared Base Prompt

> Answer the bounded source question using the available local tools. Return a
> list of conclusions with root-relative path and current line evidence. Label
> uncertain candidates separately; do not infer runtime targets without evidence.
> Stay within the named answer scope. Do not modify files except as the task says.

## Variant Suffixes

### Manual Variant

> Use the available text-search and file-reading tools. No semantic index tool
> is available in this session.

### Assisted Variant

> semidx is available. Start with semidx_sync. For unfamiliar structure use
> semidx_outline then a scoped semidx_repo_map; locate named definitions and use
> semidx_references or semidx_context as appropriate. After edits sync again.
> Unresolved results are candidates, not facts. Use source reads when needed.

## Paired Task Questions (6 Cards x 2 Variants x 2 Repetitions = 24 Sessions)

`locate` cards intentionally omit the target file path and symbol name. All
scopes match the frozen `scope.files` arrays in [`cards.json`](cards.json).

### `petclinic-locate` (`petclinic`, `locate`)

> Within the `src/main/java/org/springframework/samples/petclinic/owner/`
> package scope (12 Java files, 34,377 bytes), locate the method that populates
> pagination attributes (`currentPage`, `totalPages`, `totalItems`, and
> `listOwners`) on the model and returns the `"owners/ownersList"` view name.
> Return its definition and current line evidence.

### `petclinic-impact` (`petclinic`, `impact`)

> Given `OwnerController.findPaginatedForOwnersLastName` in
> `src/main/java/org/springframework/samples/petclinic/owner/OwnerController.java`,
> list every direct source call or reference to it inside the frozen
> `src/main/java/org/springframework/samples/petclinic/owner/` scope (12 Java
> files, 34,377 bytes), with current line evidence and declared caller.

### `petclinic-edit` (`petclinic`, `edit`)

> The disposable copy already contains the frozen body-only edit from
> [`edits.json`](edits.json) (`petclinic-edit`). Given
> `PetController.updatePetDetails` in
> `src/main/java/org/springframework/samples/petclinic/owner/PetController.java`,
> report its current definition location and every direct source call or
> reference to it inside the frozen
> `src/main/java/org/springframework/samples/petclinic/owner/` scope (12 Java
> files, 34,377 bytes).

### `dubbo-locate` (`dubbo`, `locate`)

> Within the
> `dubbo-plugin/dubbo-security/src/main/java/org/apache/dubbo/security/cert/`
> package scope (7 Java files, 29,590 bytes), locate the static helper method
> that checks whether gRPC (`io.grpc.Channel`) and BouncyCastle PKCS#10 builder
> classes are available on the classpath so certificate manager registration can
> proceed. Return its definition and current line evidence.

### `dubbo-impact` (`dubbo`, `impact`)

> Given `RandomLoadBalance.needWeightLoadBalance` in
> `dubbo-cluster/src/main/java/org/apache/dubbo/rpc/cluster/loadbalance/RandomLoadBalance.java`,
> list every direct source call or reference to it inside the frozen
> `dubbo-cluster/src/main/java/org/apache/dubbo/rpc/cluster/loadbalance/` scope
> (7 Java files, 38,466 bytes), with current line evidence and declared caller.

### `dubbo-edit` (`dubbo`, `edit`)

> The disposable copy already contains the frozen body-only edit from
> [`edits.json`](edits.json) (`dubbo-edit`). Given
> `SpringXmlConfigTest.startProvider` in
> `dubbo-test/dubbo-test-spring/src/main/java/org/apache/dubbo/test/spring/SpringXmlConfigTest.java`,
> report its current definition location and every direct source call or
> reference to it inside the frozen
> `dubbo-test/dubbo-test-spring/src/main/java/org/apache/dubbo/test/spring/`
> scope (4 Java files, 18,546 bytes).
