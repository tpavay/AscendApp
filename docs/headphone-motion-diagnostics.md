# Why a headphone session counted nothing

Every Live Climb, Just Climb and routine counts steps from headphone motion.
When a session counts nothing, its own records say why, so the answer comes from Firestore alone.

## The 2026-12-06 climb

A new climber on 1.3.0 started a Monserrate Live Climb, and it saved with 0 motion samples in 144 seconds.
Their next two sessions, a routine and a Charminar climb, were discarded with 0 steps.
The saved climb's `headphoneRouteAtStart` and `headphoneRouteAtSave` were both `family: none`, so no headphone-class audio output was connected.
In the same production database, all 168 headphone climbs that received motion had an AirPods-family output at start, so the route read itself was working.
`isMotionCapableHeadphoneConnectedAtStart` still said `true`.
That flag, and the "Headphones required" gate in front of every countdown, read `CMHeadphoneMotionManager.isDeviceMotionAvailable`.
That property reports whether the iPhone supports headphone motion, so it is true on every iPhone, headphones or not.
The gate never fired for anyone, and a climber with nothing connected was let into a climb that could not count.

## What now proves headphones are connected

`HeadphoneMotionPresenceProbe` starts a throwaway motion stream before the countdown and waits up to three seconds for one sample.
CoreMotion has no query for "connected now", and a sample is the only proof.
It runs after `HeadphoneMotionAccessGate` has settled Motion & Fitness, because iOS holds every sample back until that alert is answered.
What no sample does is set from the server, because a probe can read "no motion" for a climber whose pair works - a pair connected to another device, a model that answers late, a stream iOS is still holding back.
The Remote Config setting `headphone_presence_gate_mode` (`HeadphonePresenceGateMode`, read fresh at every start) takes three values:

| Value | No sample means |
|---|---|
| `block` | `HeadphoneSessionStartRequirement.headphonesRequired`: Live Climb and routines stop at "Headphones required" until Try Again sees a sample. |
| `warn` | `HeadphoneSessionStartRequirement.headphonesNotDetected`: both screens say "No headphone motion" and offer Start Anyway beside Try Again. |
| `off` | No probe and no wait: the countdown starts once Motion & Fitness allows counting, as it did before the probe existed. |

It ships at `warn`, and a device that has never fetched, a missing parameter and any value the app does not recognise all read as `warn`, so the check never locks a climber out unless an operator publishes `block`.
Motion & Fitness is separate and still stops every mode, because a refused stream counts nothing.
Try Again runs the probe again; Start Anyway goes to the countdown on the verdict already recorded.
Every check is also logged as `headphone_presence_checked` (mode, presence, stream error) in the app's diagnostic log, which reaches Crashlytics and Sentry only beside a later crash or error report.
The warning itself is counted in analytics (Firebase Analytics and Mixpanel) as `live_climb_start_warned` (`HeadphoneStartWarningAnalyticsEvent`), the counterpart of the `block` mode's `live_climb_start_blocked`.
It fires once when the screen appears (`action` `shown`) and once for the climber's answer (`start_anyway`, `try_again` or `close`), with `mode` (`live_climb`, `just_climb` or `routine`), `gate_mode`, the probe's `presence` and its `stream_error` (`none` when CoreMotion reported none).
A climber who saw the warning and left saves no climb, so this event is where that start is found; it carries no climber identity beyond what every analytics event already has.
`HeadphoneMotionReadinessService` still answers whether the device supports headphone motion at all, and nothing reads it as a connection.
A session resumed after the app was killed reopens without a countdown, so it is never probed.

## Reading a saved climb

`users/{uid}/workouts/{id}.sourceMetadata` is a JSON string. These keys explain missing motion:

| Key | Meaning |
|---|---|
| `sampleCount`, `didHeadphoneMotionDataFlow` | How many motion samples arrived. |
| `noMotionReason` | Present only when no sample arrived (`HeadphoneMotionAbsenceReason`). |
| `headphoneRouteAtStart`, `headphoneRouteAtSave` | The audio output: `family` and whether it was headphone-class. A routine stores no raw headphone name, because the name commonly carries the climber's own. |
| `isMotionCapableHeadphoneConnectedAtStart` | The probe saw motion before the countdown. On climbs saved before December 2026 this is device support and always `true`, so ignore it there. |
| `isMotionCapableHeadphoneConnectedAtSave` | Motion was still arriving in the four seconds before stop, or before the pause when the session ended paused. The same caveat applies to older climbs. |
| `motionDiagnostics.motionAccessAtStart`, `motionAccessAtStop` | The Motion & Fitness answer: `authorized`, `denied`, `restricted` or `not_determined`. |
| `motionDiagnostics.presenceProbe` | `presence`, `firstMotionAfterSeconds` and the probe's `streamError`. |
| `motionDiagnostics.presenceGateMode` | The server's mode when the countdown began. `warn` with a `no_motion` probe is a climber who chose Start Anyway; `off` explains a missing `presenceProbe`, which is otherwise a session resumed after the app was killed. Absent on climbs saved before it existed. |
| `motionDiagnostics.firstMotionAfterSeconds` | Seconds from recording start to the first motion update. |
| `motionDiagnostics.headphoneConnectEvents`, `headphoneDisconnectEvents` | CoreMotion's own connect and disconnect callbacks. |
| `motionDiagnostics.streamErrors`, `streamRestarts` | Stream errors by name (`not_available`, `not_authorized`, `not_entitled`, `cm_<code>`), and how often the session restarted the stream. |
| `motionDiagnostics.deviceHardware`, `osVersion` | The model identifier, such as `iPhone17,1`, and the iOS version. |

`noMotionReason` takes the most certain cause first:

| Value | Cause |
|---|---|
| `motion_access_off` | Motion & Fitness was denied or restricted. |
| `motion_access_undetermined` | Motion & Fitness was never answered. |
| `connected_without_motion` | CoreMotion reported headphones connecting, but no sample arrived. |
| `headphones_without_motion` | A headphone-class output was connected, but nothing motion-capable, such as AirPods 2 or third-party earbuds. |
| `no_headphone_output` | No headphones were connected at start or at save. |
| `unknown` | None of the above could be shown. |

## Reading a discarded session

A session that counted nothing is usually discarded, and a discarded session leaves no workout.
Its heartbeat at `users/{uid}/attempt_heartbeats/{sessionID}` carries `motionSampleCount`.
A count of 0 means no motion ever arrived, and a positive count with 0 steps means motion arrived but no steps were detected.
Heartbeats from builds before this field leave it out.

```bash
node scripts/firestore-query.mjs list users/<uid>/workouts --env prod --confirm-production
node scripts/firestore-query.mjs list users/<uid>/attempt_heartbeats --env prod --confirm-production
```
