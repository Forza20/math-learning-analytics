# Threat model

What this project protects, against whom, and which risks are accepted.
Reasons and dates are in [decisions.md](decisions.md). Report new risks against this list.

## What we protect, in order

1. **Children's privacy.** No name, age, login or stored IP address.
2. **Control of the database.** Only the owner can change its structure and access rules.
3. **Trust in the numbers.** Fake answers must not change what the dashboard says.
4. **Uptime at no cost.** Everything runs on free plans, and the game must keep saving answers.

## Who can reach what

| Who | Can | Cannot |
|---|---|---|
| Anyone with the public key | Insert answers into the allowed columns of `bronze.answer_events` | Read, change or delete rows, or label rows as simulated |
| `pipeline` (nightly run) | Read bronze, insert simulated rows, own silver and gold | Insert real rows, change or delete bronze rows, reach auth or `ratelimit` |
| `stats_reader` (Statistik repo) | Read bronze, with 2 connections and 30 seconds per query | Write anything |
| `postgres` | Everything | Not used by CI |

The project URL and the publishable key are public by design. They are not a finding.

## Threats and answers

| Threat | Answer |
|---|---|
| A script floods the table | Limits per sender and for all senders together (`0005`, `0007`). The game keeps blocked answers and retries. |
| Fake answers skew the dashboard | `CHECK` constraints on input. Silver flags answers that are too fast, wrong clocks and burst hours. Gold leaves them out. |
| Text from a stranger is shown on the dashboard | Input is limited, only text the game can produce reaches the dashboard, and tables escape it. |
| A CI secret leaks | CI uses the `pipeline` role, not `postgres`. GitHub Actions are pinned to a commit. |
| A sender is identified | The rate limit stores only a salted hash of the IP address, in a schema the API cannot reach. Old counters and salts are removed when the next answer arrives. |
| The database fills up | The nightly run warns above 250 MB and fails above 400 MB. |

## Accepted risks

- An attacker with many IP addresses can still reach the shared limit. Real answers are then delayed.
- Nobody can prove that an answer came from a child playing the game. The dashboard keeps real and simulated answers apart.
- A busy classroom can look like a burst. The warning names the hour, and the limit can be raised.
- Installing the game sends one event to GoatCounter, with device type only: no cookies and no session ID.

## Update this file when

- the game stores a new field or calls a new service
- a database role, policy or limit changes
- logins, free text or a paid plan are added
