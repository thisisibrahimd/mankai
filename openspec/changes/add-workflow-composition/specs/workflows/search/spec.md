# Spec Delta

## Purpose

Attaches memo data and declared search attributes to runs, so operators and apps can find and
filter runs by business values.

## ADDED Requirements

### Requirement: Memo
A run SHALL accept a JSON memo at start, readable through `describe`, and not indexed.

#### Scenario: Describing a run with a memo
- **WHEN** a run starts with memo `{"customer" => "acme"}`
- **THEN** `describe` returns that memo

### Requirement: Declared search attributes
Search attributes SHALL be declared in the provider with a type (string, integer, time or
boolean). A run SHALL be able to set them at start or update them from workflow code, as recorded
commands.

#### Scenario: Updating an attribute during a run
- **WHEN** a workflow calls `upsert_search_attributes(order_total: 120)`
- **THEN** `list(where: {order_total: 100..})` includes the run

#### Scenario: An undeclared attribute
- **WHEN** a workflow sets an attribute that isn't declared
- **THEN** the run faults with an error of type `configuration`
