# Deploying on the Base Test Stand (BTS)

The bot runs once a day and exits. On the BTS it runs as a Kubernetes
**CronJob** from the container image, in the same Phalanx setup as
`so-evening-tailgate`. It replaces the GitHub Actions daily sync
(`.github/workflows/daily-sync.yml`), which stays live until this is deployed.

## Image

`.github/workflows/docker.yaml` builds the `Dockerfile` on every pull request
and pushes to **`ghcr.io/lsst-so/so-shifts-slackbot`** on every push to `main`
(tags `latest`, `main`, `sha-<short sha>`) and on `v*` version tags
(`X.Y.Z`, `X.Y`). Pin a version tag or a `sha-` tag in the deployment.

The first push creates the package on GHCR. Make it readable by the BTS, either
public or with an image pull secret.

The image's entrypoint is `shifts-slackbot`. With no arguments it syncs today's
date. Arguments are passed through, so
`docker run … ghcr.io/lsst-so/so-shifts-slackbot --sheet-only` works for checks.
The image needs no volume and writes nothing to disk.

## Schedule

| Field | Value | Why |
|---|---|---|
| `schedule` | `0 8 * * *` | 08:00 every day, Chile local time |
| `timeZone` | `America/Santiago` | Keeps it at 08:00 local time across Chile's DST changes (without it the schedule is UTC) |
| `concurrencyPolicy` | `Forbid` | Never two syncs at once |
| `startingDeadlineSeconds` | `3600` | Still runs if the cluster was busy or down for up to an hour |
| `backoffLimit` | `0` | A failed run posts one alert; retrying would repeat it |
| `activeDeadlineSeconds` | `600` | Same 10-minute cap as the Actions workflow |
| `restartPolicy` | `Never` | |

The container clock is UTC. 08:00 in Santiago is 11:00 or 12:00 UTC, so it
is the same calendar day.

## Configuration

All settings are environment variables (see `.env.example` for details).

**Secrets** (Vault):

| Variable | Contents |
|---|---|
| `SLACK_BOT_TOKEN` | Slack bot token (`xoxb-…`) |
| `GSPREAD_TOKEN_JSON` | Full contents of the Google `authorized_user.json` (OAuth user token; holds a refresh token) |
| `SHIFT_SHEET_IDS` | JSON map of year → spreadsheet id, e.g. `{"2026": "<id>", "2027": "<id>"}`. Kept secret like the Actions secret; add an entry each new year |
| `NAME_ALIASES` | JSON map of sheet names → Slack names. Contains personal names. Optional |

**Plain values:**

| Variable | Value |
|---|---|
| `SLACK_STATUS_CHANNEL` | The bot's status channel (run summary + failure alerts) |
| `SHEET_LOOKAHEAD_DAYS` | Optional, default `30` |
| `SLACK_GROUP_SUPSCI`, `SLACK_GROUP_DAY`, `SLACK_GROUP_NIGHT` | Only for testing: point at test groups instead of the real ones |

## Example manifest

A plain Kubernetes version, to turn into the Phalanx chart:

```yaml
apiVersion: batch/v1
kind: CronJob
metadata:
  name: so-shifts-slackbot
spec:
  schedule: "0 8 * * *"
  timeZone: America/Santiago
  concurrencyPolicy: Forbid
  startingDeadlineSeconds: 3600
  successfulJobsHistoryLimit: 3
  failedJobsHistoryLimit: 3
  jobTemplate:
    spec:
      backoffLimit: 0
      activeDeadlineSeconds: 600
      template:
        spec:
          restartPolicy: Never
          securityContext:
            runAsNonRoot: true
            runAsUser: 1000
          containers:
            - name: shifts-slackbot
              image: ghcr.io/lsst-so/so-shifts-slackbot:<tag>
              envFrom:
                - secretRef:
                    name: so-shifts-slackbot  # the four secrets above
              env:
                - name: SLACK_STATUS_CHANNEL
                  value: "<status channel>"
              resources:
                requests: {cpu: 50m, memory: 128Mi}
                limits: {memory: 256Mi}
              securityContext:
                allowPrivilegeEscalation: false
                readOnlyRootFilesystem: true
                capabilities: {drop: [ALL]}
```

## Cut-over

1. **Test run.** Deploy with `SLACK_GROUP_SUPSCI` / `SLACK_GROUP_DAY` /
   `SLACK_GROUP_NIGHT` set to the test groups, then start a run by hand:
   `kubectl create job --from=cronjob/so-shifts-slackbot manual-test`. Check
   the pod log and the summary in the status channel.
2. **Go live.** Remove the three group overrides.
3. **Retire the GitHub Actions daily sync** (`daily-sync.yml`) the same day.
   Until then both run, and the status channel gets two summaries a day.

## Failure alerts

Unchanged: a failed run posts ":x: Shift sync failed … — see thread" to
`SLACK_STATUS_CHANNEL` and leaves the groups untouched (see the README). The
pod exits non-zero, so the failed Job also shows in the cluster.

The CronJob is more reliable than the GitHub schedule. GitHub can delay or
drop scheduled runs, and it turns them off after 60 days with no repository
activity. Even so, nothing alerts if the CronJob does not start at all.
