# Spec Delta

## Purpose

Defines how accounts are created, identified by email, changed, disabled and deleted, without
revealing which emails are registered.

## ADDED Requirements

### Requirement: Email normalization
Every operation SHALL normalize an email before use: strip surrounding whitespace, apply Unicode
NFC and lowercase it. It SHALL then require exactly one `@`, a non-empty local part, a domain with
a dot, and at most 254 characters.

#### Scenario: Mixed case and spaces
- **WHEN** a user signs up with `" Ada@Example.COM "`
- **THEN** the account's email is `ada@example.com`

#### Scenario: An invalid email
- **WHEN** sign-up receives `ada@localhost`
- **THEN** it returns `Failure([:invalid_input, {email: [...]}])`

### Requirement: Sign-up
With `:registration` on, `auth.sign_up.call(email:, password:, client:)` SHALL do the following:

- validate the input and the password policy;
- create an `acct_` account and its password hash in one transaction;
- return `Success(Registration(status: :created, account:))`.

#### Scenario: A new account
- **WHEN** sign-up receives a new email and a valid password
- **THEN** it returns `Success` with status `:created`, and the account has a password hash

### Requirement: Sign-up order of checks
Sign-up SHALL do the following, in this order:

1. validate the input and normalize the email;
2. check `sign_up_ip`, then `sign_up_email`, keyed on the normalized email;
3. call the `sign_up_guard`;
4. apply the password policy and hash the password;
5. check whether the email exists.

#### Scenario: Equal work for taken emails
- **WHEN** sign-up runs for a taken email and for a new email, with confirmation on
- **THEN** each performs exactly one password hash

### Requirement: Sign-up enumeration protection
With `:confirmation` on and the email taken, sign-up SHALL return
`Success(Registration(status: :already_registered, account: nil))`, send an `:already_registered`
delivery to that address, and create nothing.

#### Scenario: Signing up twice
- **WHEN** an email that already has an account signs up again with confirmation on
- **THEN** sign-up returns `Success` with `:already_registered`, and the owner receives an `:already_registered` delivery

### Requirement: Sign-up without confirmation
With `:confirmation` off and the email taken, sign-up SHALL return `Failure(:email_taken)`.

#### Scenario: A taken email
- **WHEN** a taken email signs up with confirmation off
- **THEN** it returns `Failure(:email_taken)`

### Requirement: Confirmation on sign-up
With `:confirmation` on, a created account SHALL be unconfirmed and SHALL receive a
`:confirmation` delivery in the same transaction.

#### Scenario: Confirmation email
- **WHEN** an account is created with confirmation on
- **THEN** a `:confirmation` delivery for that account is sent

### Requirement: Sign-up guard
When `sign_up_guard` names a container key, sign-up SHALL resolve that component on each call and
invoke `#call(email:, client:)` with the normalized email and `Client`, expecting `Success(...)`
or `Failure(reason)`. `Failure(reason)` SHALL stop the sign-up with
`Failure([:sign_up_denied, reason])`, and nothing SHALL be created or sent.

#### Scenario: Invite-only app
- **WHEN** the guard returns `Failure(:not_invited)` for an email
- **THEN** sign-up returns `Failure([:sign_up_denied, :not_invited])`, and no account or delivery exists

#### Scenario: Same answer for existing emails
- **WHEN** the guard denies an email that already has an account
- **THEN** sign-up returns the same `Failure([:sign_up_denied, ...])` it gives for a new email

### Requirement: Sign-up rate limits
Sign-up SHALL return `Failure([:rate_limited, retry_after])` when `sign_up_ip` or `sign_up_email`
is exceeded, right after input validation.

#### Scenario: Too many sign-ups from one IP
- **WHEN** one IP signs up 11 times within an hour with defaults
- **THEN** the 11th returns `Failure([:rate_limited, retry_after])`

### Requirement: Email change
`auth.change_email.call(principal:, new_email:, client:)` SHALL require a recent sign-in and
check `change_email_account`. A `new_email` equal to the current email SHALL return
`Failure([:invalid_input, {new_email: [...]}])`.

#### Scenario: Not recent
- **WHEN** the principal signed in 30 minutes ago with a 10-minute window
- **THEN** it returns `Failure(:reauthentication_required)`

#### Scenario: Same address
- **WHEN** a user changes their email to the address they already have
- **THEN** it returns `Failure([:invalid_input, {new_email: ["is your current email"]}])`

### Requirement: Email change with confirmation
With `:confirmation` on and a free `new_email`, change_email SHALL set `pending_email`, send
`:email_change_confirmation` to the new address, leave `email` unchanged, and return `Success()`.

#### Scenario: Changing email with confirmation
- **WHEN** a recently signed-in user changes to a free address with confirmation on
- **THEN** `pending_email` is set, `email` is unchanged, and a confirmation is sent to the new address

### Requirement: Email change to a taken address
With `:confirmation` on and `new_email` taken, change_email SHALL return the same `Success()`. It
SHALL record no pending change and send `:already_registered` to `new_email`. With
`:confirmation` off, it SHALL return `Failure(:email_taken)`.

#### Scenario: Probing for a registered address
- **WHEN** a user tries to change their email to an address another account uses, with confirmation on
- **THEN** the result is the same as for a free address, `pending_email` is unchanged, and that address receives `:already_registered`

### Requirement: Email change without confirmation
With `:confirmation` off and a free `new_email`, change_email SHALL update `email` at once and
send `:email_changed` to the old address.

#### Scenario: Immediate change
- **WHEN** a user changes email with confirmation off
- **THEN** `email` is updated, and the old address receives `:email_changed`

### Requirement: Disabled accounts
An account with `disabled_at` set SHALL NOT sign in. Resolving one of its sessions SHALL fail with
`:disabled`.

#### Scenario: A disabled user's session
- **WHEN** an admin disables an account that has an active session
- **THEN** the next `auth.current` call for that session returns `Failure(:disabled)`

### Requirement: Account deletion
`auth.delete_account.call(principal:)` SHALL require a recent sign-in. It SHALL delete the
account, its password, identities and sessions, and emit `mankai.auth.account_deleted`.

#### Scenario: Deleting an account
- **WHEN** a recently signed-in user deletes their account
- **THEN** the account and all its sessions are gone, and further requests with the old session are unauthenticated
