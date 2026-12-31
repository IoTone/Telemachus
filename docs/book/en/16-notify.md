# Telling people and programs


Work in TMach often finishes when nobody is looking. There are two ways to hear about it: a webhook tells a program, and an email tells a person. Both start from the same short list of events.

| Event | When |
|---|---|
| `run.completed`, `run.failed` | A workflow run ended |
| `job.completed` | A background job finished |
| `object.created`, `object.deleted` | A file arrived or was deleted |
| `review.decided` | Somebody decided a review |
| `ping` | You asked for a test |

**Neither ever carries content.** A message holds ids, a status and a link. A document's text would otherwise end up in another company's logs or somebody's inbox, outside every permission TMach enforces. The receiver fetches the rest with its own credentials, and gets only what those allow.

## Webhooks

```sh
curl -s -X POST $B/api/webhooks -H "$A" -H "$J" \
  -d '{"url": "https://example.com/hooks/tmach", "events": "run.completed,run.failed"}'
curl -s -X POST $B/api/webhooks/$ID/ping -H "$A"
```

The first answer holds a `secret`, once. Every delivery is signed with it, and your receiver should check the signature before believing anything:

```python
import hashlib, hmac, time

def genuine(secret, headers, body):              # body: the raw bytes
    stamp = headers["x-telemachus-timestamp"]
    if abs(time.time() - int(stamp)) > 300:
        return False
    want = "v1=" + hmac.new(secret.encode(), stamp.encode() + b"." + body,
                            hashlib.sha256).hexdigest()
    return hmac.compare_digest(want, headers["x-telemachus-signature"])
```

The timestamp is inside the signed text, so an old message cannot be sent again with a fresh date.

Answer with a 2xx within ten seconds and do the work afterwards. Any other answer is tried again after one minute, then two, then four, up to ten attempts in all; after that the delivery is `dead` and stays listed. A retry carries the same `x-telemachus-delivery` id. Keep the ids you have handled, because a receiver that did the work and then lost the connection will be told again.

## Email

An operator configures one mail relay for the instance (`PUT /api/email-transport`) and can check it with a test message. Notification mail is then sent only when every one of these is true:

1. The instance allows that category. **None is allowed until an operator turns it on.** Otherwise an upgrade could mail every member once for each uploaded file.
2. The team, and the company when there is one, has not switched it off.
3. The person has a confirmed address and has not switched it off. A person can always say no.
4. The person may read the thing the message is about.

There are four categories: workflows, jobs, documents and reviews. They are fewer than the events on purpose, because nobody wants to hear about successes and not failures.

## Invitations and forgotten passwords

These two are not notifications, and the switches above do not touch them.

- **An invitation** is `POST /api/members` with an `email`. The link works for 72 hours, and following it also confirms the address. With no mail relay configured, the answer holds a token to pass on by hand.
- **A password reset** is `POST /api/password-reset`. The link works for one hour. It takes an `address`, and answers the same whether or not that address belongs to an account, so the page cannot be used to find out who has one.

Redeeming a reset link does not get past a second factor and does not reactivate a suspended account.

## Files to open

`domain/events/events.rkt` (the list), `domain/hooks/webhooks.rkt`, `domain/mail/mail.rkt`, `domain/events/describe.rkt` (what a message says), `domain/accounts/`, `docs/design/email-notifications.md`.
