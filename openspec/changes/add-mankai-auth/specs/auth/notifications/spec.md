# Spec Delta

## Purpose

Defines how mankai-auth asks the app to send emails, without generating tokens or sending mail
itself, and what each delivery's recipient and token purpose are.

## ADDED Requirements

### Requirement: Notifier lookup
Operations SHALL resolve the component named by `notifier` from the container at each delivery,
and call it with one `Delivery`. A missing component SHALL raise `ConfigurationError` naming the
key.

#### Scenario: Reloaded notifier
- **WHEN** the notifier's code changes and is reloaded in development
- **THEN** the next delivery uses the new code without a restart

### Requirement: Delivery values
A `Delivery` SHALL be a frozen value with `kind`, `account_id` and `email`, the address to send
to. It SHALL NOT contain a token, a password or a password hash.

#### Scenario: A reset delivery
- **WHEN** a reset is requested for `ada@example.com`
- **THEN** the notifier receives `Delivery(kind: :reset_password, account_id: "acct_…", email: "ada@example.com")`

### Requirement: Delivery kinds
`kind` SHALL be one of `:confirmation`, `:reset_password`, `:invitation`, `:unlock`,
`:email_change_confirmation`, `:email_changed`, `:password_changed`, `:already_registered` and
`:reset_unknown_email`. Only `:reset_unknown_email` SHALL have a nil `account_id`.

#### Scenario: Unknown recipient
- **WHEN** `notify_unknown_recipients` is true and a reset is requested for an unregistered email
- **THEN** the delivery's `account_id` is nil and its `email` is that address

### Requirement: Recipients
Each `Delivery#email` SHALL be the address given for its kind in design.md's delivery table. For
`:email_change_confirmation` that is the new address. For `:email_changed` it is the address
before the change. For `:already_registered` it is the address that was used.

#### Scenario: Two recipients
- **WHEN** a user changes from `a@x.com` to `b@x.com` with confirmation on
- **THEN** `b@x.com` gets the confirmation, and after confirming, `a@x.com` gets `:email_changed`

### Requirement: Token purpose per kind
Each kind SHALL map to at most one token purpose, as listed in design.md:

- `:confirmation`, `:reset_password`, `:invitation` and `:unlock` map to the purpose of the same
  name;
- `:email_change_confirmation` maps to `:email_change`;
- every other kind needs no token.

`Mankai::Auth::Delivery#token_purpose` SHALL return it, or nil.

#### Scenario: A job building a link
- **WHEN** a delivery job receives `:email_change_confirmation`
- **THEN** `delivery.token_purpose` is `:email_change`, and `auth.tokens.issue(:email_change, account_id)` returns a token for the link

### Requirement: Delivery inside the transaction
Operations SHALL call the notifier inside their store transaction, after their writes, so a
transactional notifier, such as a job enqueue that joins the transaction, rolls back with them.

#### Scenario: Rolled-back sign-up
- **WHEN** an app's transaction wraps sign-up and then rolls back, with a notifier that enqueues on the same database
- **THEN** no confirmation job exists

### Requirement: Notifier failures
If the notifier raises, the operation SHALL roll back its writes and re-raise. Notifier errors are
app bugs.

#### Scenario: Broken notifier
- **WHEN** the notifier raises during sign-up
- **THEN** the exception propagates, and no account is created

### Requirement: Optional notifier
When `notifier` is unset, which is allowed only without `:recovery` and `:confirmation`, and with
`:lockout` only under `unlock_strategy: :time`, operations that would send `:password_changed` or
`:email_changed` SHALL skip the delivery.

#### Scenario: No notifier configured
- **WHEN** a password is changed in an app with no notifier
- **THEN** the change succeeds, and no delivery is attempted
