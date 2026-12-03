# Protocol

## Questions to answer before writing types
1. Steering: normalized -1..1, or raw degrees? Why?
2. Throttle/brake: press/release events, or part of a state snapshot sent every tick? Trade-offs of each?
3. Phone disconnects while throttle is held. What must the server do, and how does it detect it?
4. Send rate (Hz)? What limits it from above and below?
5. Pairing/auth: how does the server know this phone is allowed to send input?
6. Message ordering: what if packets arrive late or out of order?

## Decisions
(fill in as you decide, with the reason)