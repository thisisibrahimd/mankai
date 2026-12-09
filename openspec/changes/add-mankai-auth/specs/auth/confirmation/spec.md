# Spec Delta

## Purpose

Defines how an account proves it owns its email address, on sign-up and when the email changes.

## ADDED Requirements

### Requirement: Confirming an account
With `:confirmation` on, `auth.confirm.call(token:)` SHALL verify a `:confirmation` token, set
`confirmed_at` to now, and return `Success(Account)`.

#### Scenario: Clicking the link
- **WHEN** a new user opens their confirmation link
- **THEN** the account's `confirmed_at` is set

### Requirement: Confirmation failures
`confirm` SHALL return `Failure(:invalid)`, `Failure(:expired)` or `Failure(:stale)` from the token
and change nothing. An already-confirmed account's token SHALL be `Failure(:stale)`.

#### Scenario: Clicking twice
- **WHEN** the same confirmation link is opened twice
- **THEN** the second returns `Failure(:stale)`

### Requirement: Grace period
`allow_unconfirmed_for` (default 0) SHALL let an unconfirmed account sign in until that long after
creation.

#### Scenario: No grace period
- **WHEN** `allow_unconfirmed_for` is 0 and an unconfirmed account signs in correctly
- **THEN** authentication returns `Failure(:unconfirmed)`

### Requirement: Resending
`auth.resend_confirmation.call(email:, client:)` SHALL return `Success()` for any valid email. It
SHALL send `:confirmation` only to an existing, unconfirmed, enabled account, and SHALL check the
`confirmation_ip` and `confirmation_email` buckets.

#### Scenario: Resend for a confirmed account
- **WHEN** a resend is requested for an already-confirmed email
- **THEN** it returns `Success()`, and no delivery is sent

### Requirement: Confirming an email change
`auth.confirm.call(token:, purpose: :email_change)` SHALL verify an `:email_change` token. It SHALL
then move `pending_email` to `email`, clear `pending_email`, set `confirmed_at`, and send
`:email_changed` to the old address. It SHALL return `Failure(:email_taken)` if another account
took that email meanwhile.

#### Scenario: Confirming a new address
- **WHEN** the user opens the email-change link sent to their new address
- **THEN** `email` is the new address, and the old address receives `:email_changed`

#### Scenario: Taken meanwhile
- **WHEN** another account registered the pending email before confirmation
- **THEN** it returns `Failure(:email_taken)`, and `email` is unchanged

### Requirement: Superseded email change
Starting a new email change SHALL replace `pending_email`, so earlier email-change tokens return
`Failure(:stale)`.

#### Scenario: Changing twice
- **WHEN** a user requests a change to `b@x.com` and then to `c@x.com`
- **THEN** the `b@x.com` link returns `Failure(:stale)`
