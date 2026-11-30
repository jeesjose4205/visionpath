# Phase 4 baseline failure audit

The baseline on 2026-11-30 was 455 passed / 22 failed. No tests were disabled. Tests below were updated only where the previous navigation safety behavior had intentionally changed; the new assertions retain checks on relative values, detection continuity, deduplication, and absence of fabricated information. The final full-suite result is recorded in the main report.

| Baseline test | Cause and action |
|---|---|
| associates depth for an object sitting low in the frame | Expected a metric distance from a relative stub. Kept association/proximity checks and asserted null metres. |
| blocked region without any object is a depth-only unknown obstacle | Expected synthesis from an unvalidated prior. Asserted no fabricated object. |
| navigation: pathFullyBlocked yields STOP | Warning wording changed; asserted the actual cautious stop warning. |
| every detected object gets its OWN calibrated distance | Assumed unvalidated relative-to-metric conversion. Replaced with independent relative-value and null-metre assertions. |
| a close object still gets a distance when its box has no depth cells | Assumed box size supplies metres. Asserted missing metric values. |
| objects at different horizontal positions keep independent meters | Assumed metres; retained independent relative ordering checks. |
| moving object distance is temporally smoothed (EMA) | Assumed unvalidated metric output; checked relative changes and absence of metres over three frames. |
| low-confidence distance is labeled approximate | Assumed low-confidence relative output is metric; checked low confidence and no metric label. |
| navigation voice without distance keeps the existing message | Natural sentence wording changed; updated expected sentence. |
| STOP message names the primary blocker when known | Existing stop warning deliberately uses uncertain generic wording; updated expected sentence. |
| geometric embedding is resistant to in-plane roll after alignment | Likely sign error after mirroring. A local one-line sign correction passed the focused test, but changes the geometric embedding space used by stored unversioned enrollments. Reverted pending a versioned migration and validation of existing templates. Unresolved. |
| omits the distance when depth has no valid reading | Natural sentence wording changed; updated expected sentence. |
| never invents a distance for an unreadable object | Natural wording now uses lowercase; retained explicit no-distance assertion. |
| an unknown obstacle is named only when nothing else is | Natural sentence wording changed; retained ghost ordering assertion. |
| an empty frame reports the clear path, not an object | Unsupported clearance/steering was removed; now asserts silence. |
| a very close obstacle replaces the whole scene list | Warning wording changed; retained urgent replacement assertion. |
| after the danger passes only real changes are announced | Warning wording changed; retained scene-change assertions. |
| announces a position change, then respects the cooldown | Steering instructions removed; retained position-change and cooldown checks. |
| a distance is only re-spoken once it moved 0.3 m | Steering removed; retained distance-change deduplication checks for supplied test data. |
| without depth the proximity band still guides the user | Proximity alone no longer declares arrival; retained change/deduplication and active tracking checks. |
| a very close box counts as arrival when depth is unavailable | Box-only arrival is unsafe; asserted the search remains tracking. |
| keeps the target through a short gap, then reports losing it | Unvalidated turn instruction removed; retained grace-period and loss checks. |
