# Thanos

Salesforce app that purges old records: a policy (object + retention days + filters) is simulated, approved, and only then deleted. It can also run daily. See `README.md` for the user-facing overview.

This app deletes data in bulk. When in doubt, choose the option that deletes less.

## Conventions

- UI text, labels, error messages, code comments, test names in Jest and commit messages are in Portuguese. Code identifiers are in English.
- The app is called **Thanos** on screen, but API names keep the original `Purge*` / `Expurgo_de_Dados`. Don't rename them.
- Source API version 67.0. Apex states its access mode explicitly (`WITH SYSTEM_MODE`, `as system`, `AccessLevel.SYSTEM_MODE`); access is controlled by the custom permissions checked in `PurgeService` and `PurgeController`.
- Every new component must be added to `manifest/thanos-package.xml`.

## Architecture

| Component | Role |
| --- | --- |
| `PurgeController` | Bridge between the screen and the service. Every method rethrows as `AuraHandledException` |
| `PurgeService` | All business rules: permissions, retention, approval, scheduling, expiry |
| `PurgeQueryBuilder` | Turns structured filters into SOQL |
| `PurgeBatch` | Single engine: counts (simulation) or deletes (after approval) |
| `PurgeStore` | The only write path for `PurgePolicy__c` and `PurgeRun__c` |
| `PurgeScheduler` | Scheduled class. Loads `PurgeScheduledRun` by name, so the scheduled job doesn't block deployments |
| `purgeManager` | Main LWC, tabs Configurar and Acompanhar |
| `purgeFieldPicker` | Searchable dropdown, used for Objeto and Campo |
| `purgeScheduleOverview`, `purgeSampleModal`, `purgeApproversModal` | Automatic policies list and modals |

Configuration is in custom metadata: `PurgeAllowedObject__mdt` (allowed objects and minimum retention) and `PurgeSetting__mdt.Default` (daily hour, approval window).

## Safety rules that must not be weakened

- Only objects in `PurgeAllowedObject__mdt` can be purged, never below their minimum retention.
- Users never type SOQL. Field, operator and value type are validated, and values are escaped, including the backslash.
- Approval deletes exactly the query that was simulated, stored in `PurgeRun__c.Query__c` with a fixed cutoff date.
- Simulations expire after the configured window. Missing or invalid configuration blocks the action; it never falls back to a default.
- In production, whoever simulated can't approve, and neither whoever last saved a policy (`SavedBy__c`) nor whoever last changed its rule (`RuleChangedBy__c`) can activate its daily run. Don't use `LastModifiedById` for this: toggling the daily run also changes it. Sandboxes allow both.
- The approver also needs delete permission on the object.
- Activating the daily run requires a simulation of the current version. Changing the rule turns the daily run off.
- One run at a time per object, enforced by the unique field `PurgeRun__c.RunningKey__c`, which the trigger fills while a run is active. The count in `requireNoRunning` alone can't stop simultaneous requests. Daily policies run one after another, and a failure in one doesn't stop the rest. If a run is cancelled or its job dies, the next hourly job resumes the policies that haven't run in that cycle.
- Triggers reject changes to policies and runs made outside `PurgeStore`, even by administrators. Deleting a policy manually is allowed; deleting a run is not.
- Deleted records go to the Recycle Bin. Don't empty it from code.

## Commands

```sh
npm install
npm run lint
npm test
sf project deploy start -x manifest/thanos-package.xml -o <org> --test-level RunSpecifiedTests --tests PurgeTest
```

Add `--dry-run` to validate without deploying. For small changes, deploy only the changed files with `-d`.

Ask before deploying to production, approving a run, or changing data in any org.

## Pitfalls

- **Settings get overwritten.** `customMetadata/PurgeSetting.Default` has `DailyHour__c = 2`, but an org may use another hour (the development sandbox uses 18). Deploying the full manifest replaces it. Read the org's value first, and leave that record out of the deployment or keep its value.
- **The job runs hourly** and starts policies at the configured hour, in the org's time zone. At other hours it only resumes a cycle that was interrupted. Changing the hour needs no rescheduling. Avoid deploying around that time.
- **Icon color** is `#6F3C89`. Never set `--slds-c-icon-color-background` on `:host`: it is inherited and turns the small icons into solid squares. Only `.card-icon` sets it. Icons inside buttons use `--slds-c-icon-color-foreground`.
- **Tab icons** come from a fixed Salesforce set (`motif`), each with its own color.
- **Record links** use `NavigationMixin` so they open as console tabs. Modals can't navigate there: they close and return the record id to `purgeManager`.
- **`purgeFieldPicker` stands in for `lightning-combobox`**: it must keep `reportValidity()`, `name` and `event.detail.value`, which `purgeManager` relies on.
- **`PurgeTest` uses `PurgePolicy__c` as the target object**, so it doesn't depend on business objects. Permissions, sandbox flag, hour and approval window are replaced through the `*ForTest` variables in `PurgeService`.
- `getRuns` shows at most about 2,000 runs, the platform limit for `OFFSET`.
