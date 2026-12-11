# SharkDuck control.40 device adapter

This adapter is for the kissqy V164/control.40 build with native API 40. It keeps the installed robotd binary, working directory, configuration, servo calibration, policies and models. The App's stock API 40 mode continues to support video and read-only telemetry before the adapter is installed.

## Deployment and rollback

The isolated control profile switches robotd's local socket to a dedicated group directory. A systemd socket then serves the original local path. The selected phone uses SharkDuck's existing timed control protocol over TCP 8091. The official 8080/8443 viewer keeps its video and allowlisted read methods. In the isolated profile, native robotd writes from legacy WebRTC, UDP and Bluetooth clients are refused. The physical padd service keeps its existing inputs and commands, with priority over phone input. The managed btd service retains Bluetooth advertising and supported read methods, including robot health and policy information. Its advertising and device configuration services use separate paths. This does not change which Bluetooth names the Android nearby scan recognizes.

Use the source on the selected Zero from a directory containing the zero folder. Source verification can also run off-device.

1. Run source validation.

       python3 -B -m zero.control40.install --check-source

2. Confirm the robot is supported, the servos have verified torque off, the physical pad is disconnected, and the current phone and Zero have stable private IPv4 addresses. If the camera, Bluetooth, pad or robot service uses a different socket or systemd identity, the preflight reports the configuration for review. It also identifies established clients on the legacy Unix socket. Close unmanaged diagnostic sessions before retrying. Services stay running if a client is unknown or has no verified cgroup. Run the read-only preflight with those addresses.

       sudo python3 -B -m zero.control40.install --preflight --bind <zero-ip> --allow-client <phone-ip>

3. Schedule the handover with the user. Installer consent is explicit because robotd and running input/media units must restart and legacy network control becomes read-only while the profile is active.

       sudo python3 -B -m zero.control40.install --apply --bind <zero-ip> --allow-client <phone-ip> --confirm-control-profile

4. Check the phone can see API 40 telemetry and video. The installer checks build identity and the local HTTP health reply before enabling the new control capability. Verify one physical action at a time with safe device positioning, then test pad takeover, lost app connectivity and deliberate reconnect. Report motion commands as accepted separately from verified posture.

5. To restore the original socket and permissions profile, begin with confirmed torque off and run:

       sudo python3 -B -m zero.control40.install --rollback

The installation journal records hashes and previously running units. Rollback restores the original startup parameters by removing the profile's own unit overrides and starts its previously running units. A changed file or unresolved neutralization record requires review; the journal is retained. An installation interrupted before service handover keeps the stock units running. The dedicated system account may remain after rollback.

## Control guarantees and limits

- A trusted padd writer is identified by Unix peer credentials, process start value and the configured systemd cgroup. The guard subscribes to kernel hotplug events before reading input capabilities. Attachment changes invalidate old intent even if the pad disappears between snapshots. The broker closes the retired physical connection so padd can reconnect through its existing systemd restart policy. An old connection cannot regain its write role after reattachment. Unknown readings suspend authorization.
- An App movement lease uses device monotonic time and a sequence-bound single-use 350 ms permit. Successful continuous input can renew it. The device asks its watchdog to clear its own continuous input after 400 ms. A newer or physical input interrupts that lease.
- Phone input and physical writes share the same serialized robotd connection. Normal release confirms zero velocity, previously driven head and mouth channels, and the held call. The adapter also clears the previously driven physical channels, including a body pose, on a confirmed gamepad detach. Its trusted physical identity is checked again at actual IPC submission.
- A closed write lane with an uncertain receipt locks both writers and keeps telemetry available. The App reports a control fault and leaves neutralization unconfirmed. The persisted process-generation record is cleared during orderly shutdown only after both input sources are settled and the original FIFO responds to the final barrier. The record prevents a replacement adapter from opening another write lane to the same daemon. A controlled recovery requires independent evidence that robotd has a new process generation and reports fresh, confirmed torque off. The installer journals the stock restore phase so a failed startup or verification can be retried.
- Native control.40 independently expires velocity and the held-call level. It stores the last head and mouth intent. If the protected native channel itself breaks, a failed cleanup cannot prove that those physical outputs have returned to neutral. An automatic all-channel guarantee for that fault would require per-channel expiry inside the native intent driver or an independent physical cutoff.
- The short trigger sends one native chirp on its rising edge and reports the native acknowledgement. Holding the other trigger keeps the native held call active until release or expiry.
- On the private network the phone address allowlist restricts which sessions can mutate. Each session uses an ephemeral cookie and distinct permit. Use a trusted Wi-Fi or hotspot and stable address assignments for this profile.
- Command acceptance is a native receipt. Fresh native servo/readback state describes HOME and actual torque; an ACK does not establish physical completion. Sequence-bound drive and head lanes handle cancellations in the App.
- API and behavior were verified from the official V164 native archive retained by V167, including robotd IPC, padd and mediad routing. The bridge is independent code. The adapter reuses SharkDuck's own lease and continuous frame validation. The deployment and real robot movement require separate verification on the actual Zero.
