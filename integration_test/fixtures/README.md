# Local V340 fixture

Run the fixture with Python 3 on the host. It selects a free loopback port
and prints it as a JSON line. Use adb reverse for the same loopback address
on a connected phone, or use the emulator's host alias when available.

This test double covers the HTTP handshake, cookie reuse, status and
event-stream transport, prepare, sequenced input and release. Its V340
response shape follows [zero_web.py](https://github.com/kissqy/Microduck-kissqy/blob/a8973f2f19857a2f39c3f60c15f157d33d333c06/versions/v340/console/zero_web.py),
[zero_robot.py](https://github.com/kissqy/Microduck-kissqy/blob/a8973f2f19857a2f39c3f60c15f157d33d333c06/versions/v340/console/zero_robot.py),
[controls.py](https://github.com/kissqy/Microduck-kissqy/blob/a8973f2f19857a2f39c3f60c15f157d33d333c06/versions/v340/console/controls.py),
and [remote_input.py](https://github.com/kissqy/Microduck-kissqy/blob/a8973f2f19857a2f39c3f60c15f157d33d333c06/versions/v340/console/remote_input.py).

Test drivers can POST JSON to /_fixture/scenario with any of these fields.

- status merges synthetic fields and emits an SSE update.
- physical toggles the synthetic robot-local controller and retires the
  remote controller when the physical one takes precedence.
- drop_streams ends active subscriptions.
- extension enables the separate SharkDuck v1 capability and action fixture.
- fault queues one route-specific behavior. Set path and one or more of
  gate, drop, drop_reply, code and body. A named gate blocks before dispatch.
  drop_reply consumes the action or control input and suppresses its reply.
- open_gate signals a named gate, which should be unique per scenario.

GET /_fixture/observations exposes requested paths and sanitized action and
control records for assertions. Python fixture smoke verifies the harness
itself. App integration checks use the App client against this fixture.
Actual adapter IPC, device timing, controller hardware and video require
their respective tests.
