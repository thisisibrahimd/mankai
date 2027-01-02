# workflows/sagas Specification

## Purpose

Helps workflows undo completed steps when a later step fails, by registering compensations and
running them in reverse order.

## Requirements

### Requirement: Registering and running compensations
A `Saga` SHALL record a compensation after each successful step and, when compensating, run the
compensations in reverse order of registration, as shielded workflow code.

#### Scenario: Booking a trip
- **WHEN** flight and hotel bookings succeed, the car booking fails, and the workflow compensates
- **THEN** the hotel is cancelled, then the flight, even if the workflow is being cancelled

### Requirement: Compensation failures
By default, a failing compensation SHALL not stop the remaining ones. The saga SHALL return every
compensation error. With `parallel: true`, compensations SHALL run concurrently.

#### Scenario: One compensation fails
- **WHEN** cancelling the hotel fails, and cancelling the flight succeeds
- **THEN** both compensations ran, and the saga returns `Failure` listing the hotel error
