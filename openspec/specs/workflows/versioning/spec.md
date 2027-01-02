# workflows/versioning Specification

## Purpose

Lets teams change workflow code while runs are open, without breaking their replay, by marking new
code paths with named patches.

## Requirements

### Requirement: Patched code paths
`patched?(name)` SHALL return true for runs that reach it for the first time on code containing
the patch, and record that. It SHALL return false for runs whose history passed that point
without it.

#### Scenario: Changing a workflow mid-flight
- **WHEN** a deploy adds `if patched?(:skip_approval)` around a new path
- **THEN** runs that already passed that point replay the old path
- **AND** new runs take the new path

### Requirement: Retiring patches
`deprecate_patch(name)` SHALL keep replay compatible with histories that recorded the patch, while
no longer branching on it, so the old path can be deleted once old runs have closed.

#### Scenario: Removing the old path
- **WHEN** every run from before the patch has closed, and the code calls
  `deprecate_patch(:skip_approval)` with only the new path
- **THEN** histories that recorded the patch still replay without non-determinism errors
