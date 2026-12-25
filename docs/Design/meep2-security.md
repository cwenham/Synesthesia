# Meep2's security model in Synesthesia

Written 28 November 2026. Synesthesia brought up to date with Meep2's permissions work (seven phases, merged to Meep2's `main` as fa6b467), following Meep2's hand-over, `docs/Design/synesthesia-handover.md`, and the protocol in its `docs/clients.md`. The work is on the branch `meep-security`, made from `main` at d882e0b, not committed, merged or pushed. It covers what was built, what I tried in the app and against real daemons, decisions made while building, what I found in the hand-over, and questions for you to answer inline.

![This Mac's credential settings: watcher's credential read and its key checked, and the daemon's refusal after it was revoked, one reason to a line](images/security-credential-refused.jpg)

## What's built

- **Counts:** `denied`, the thirteenth of each module's counts (`ModuleStats.denied`, `CountKind.denied`), read from subscriptions, stats and the pipeline detail.
  - **Nothing was misread before:** Synesthesia reads counts by the names `hello` gives, and totals by name, so `sourced` and the bytes moving one place along changed nothing. `denied` was simply dropped.
  - **Where it shows:**
    - a tile's rate line, in red: "10.0/s, 10.0/s denied";
    - a Denied column in the module table, with the module's permissions on hover;
    - a Denied row in the hover card;
    - the pipeline's and host's failing rates, which now count denials with failures and refusals.
- **Gated modules:** `GraphModule.permissions`, from the daemon's graph and `meep lsp`'s alike, carried to `MeepModule.permissions`.
  - **The tile's detail line** says what's needed, as "needs ReadNotes", in place of a bare `@permission`. The canvas's glyph atlas can't draw 🔒 (question 1).
  - **The module table** puts a lock beside a gated module's name.
  - **The hover card** says "Gated: a message needs ReadNotes to reach it" (for a source, what the pipeline must hold to start). With denials it adds how many, what they lacked, and that a probe shows each reason: why, where it's shown.
- **Refusals in taps:** `TappedMessage.refusal` reads a `PermissionDenied` as a `Refusal`: its gate, what it needed (with scopes, as `meep.files.write:~/notes/**`) and its reasons.
  - **A probe's row** shows "WriteLine #2 needs ReadNotes" beside the type. Opened, it shows "Refused at WriteLine #2", then each permission with its reason under it, above the JSON.
  - **`PermissionDenied` counts as an error** (red, and on `@errors` wires), as does any message whose content has an `Error`.
  - **A family's top:** the pipeline's own `VerifiedMessage` (`Pipeline`) and a client's (`Client`) aren't modules. A probe's family shows them as "VerifiedMessage from the pipeline's own credential" or "…from the credential of the client that sent it in", with what that means on hover, rather than as buttons that pick out nothing.
- **Connecting with a credential** (phase 7), in a new target, `Credentials`, which imports no UI:
  - **`Credential`** reads an OpenSSH certificate (`-cert.pub`, or `.credential` as `meep trust issue` names it): key ID, serial, principals, dates, its `name@meep` permissions, its key and its authority's fingerprint.
  - **`ClientIdentity`** makes an SSHSIG and the request headers `docs/clients.md` describes: `Meep-Credential`, and an RFC 9421 `Signature-Input` and `Signature` labelled `meep`, with `Content-Digest` when there's a body.
  - **Three ways to sign** (`SSHKeySigner`), none running `ssh-keygen`:
    - `InProcessKey`: an unencrypted OpenSSH key file, Ed25519 or P-256, as `meep daemon client` makes. A key with a passphrase is sent to ssh-agent, saying so.
    - `AgentKey`: ssh-agent's protocol on `SSH_AUTH_SOCK` or a socket given, so a key with a passphrase works, as do agents that keep keys in the Secure Enclave or on a security key.
    - `EnclaveKey`: a P-256 key Synesthesia makes in this Mac's Secure Enclave. Its handle is kept beside the hosts file in `keys/`, with a `.pub` for `meep trust issue`.
  - **`DaemonConnection`** signs `/ws`'s upgrade when given an identity, over the socket (`Host: localhost`), through an SSH tunnel, or over TLS. Without one it connects as the daemon's own user, as before.
  - **A refused upgrade says why:** the 401's or 403's body (chunked, as Kestrel sends it) becomes `HostError.refused`, with its `details` one to a line: "The daemon refused watcher's credential. … Revoked: watcher's credential, serial 1, is revoked."
  - **A socket the daemon closes** gives its reason: "The daemon closed the connection: Its credential was revoked, expired, or no longer holds what it was given."
- **Remote daemons over TLS:** `TLSStream` (Transport, Network.framework).
  - **Trust:** the daemon's certificate is trusted by a PEM file given (its authority's, or its own), or by this Mac's roots.
  - **A client certificate** comes from the person's Keychain, chosen by name and kept by its SHA-256.
  - **Addresses** are tried together by Network.framework, so a `.local` name's silent IPv6 address doesn't hold a signature up until it's stale.
  - **Failures say what's likely wrong:** an untrusted daemon certificate, a client certificate refused or missing. Under TLS 1.3 that last one shows only as a connection closed as soon as it opened, and is explained as such.
- **Hosts:** `HostStore` keeps how each added host is reached (`Reach`: `.ssh(SSHTarget)` or `.https(HTTPSTarget)`) and a credential for any host by name, `local` included (`CredentialChoice`: the credential's file and where its key is). A `hosts.json` from before reads as it was.
- **Refused, as a status:** `MeepHost.Status.refused(reason)`.
  - **Where it shows:** a red dot, the reason in red in the header, "refused Synesthesia's credential; as last seen" on the host's plate, and "refused Synesthesia" in the tools.
  - **Retrying:** a refused host is tried again every 15 seconds, not 3, and at once when its credential is changed.
  - **A key that won't sign** (ssh-agent without it, say) is a refusal too, saying so.
- **The settings** (`CredentialViews.swift`):
  - **Credential…** beside a host's status opens "How Synesthesia connects to This Mac":
    - Connect as the daemon's own user, or a credential: its file, and its key as a key file, ssh-agent (with its socket) or the Secure Enclave (Make a Key).
    - Below that, what the credential says: whose, the three `meep.daemon.*` permissions held or not, valid until, issued by. Then whether its key is there and signs, checked as the fields change, so a wrong key file is caught before connecting.
    - Then what the daemon last said: "Connected as watcher2" with what it may do, or its refusal one reason to a line.
    - **Connect** applies the settings and stays open to show the answer; **Done** closes it.
    - The key file follows the credential when it's the one beside it, as `meep daemon client` leaves them.
    - Its rows are always there, and the boxes are a fixed height, so it's the same height whatever it shows (your note on tallest states).
    - For a TLS host, the address, the certificate to trust it by and the client certificate are there too.
  - **Add Host…** chooses "Through SSH" or "Over TLS", each with the credential's fields. It's as tall as TLS needs, but gives way in a small window, its fields scrolling, so its buttons stay in sight.
  - **The header** says "as watcher2 · observe" (or "as its own user") beside the status, with what each permission allows on hover.
- **`meep.daemon.*` in place of capabilities:** `DaemonInfo.permissions` and `client`, with `DaemonPermission` (observe, inject, control) and `holds(_:)`.
  - **The composer** says what's missing when it can't send: "Needs meep.daemon.inject, which watcher2's credential doesn't hold", and how to get it.
  - **Gates on the way:** it names any gated module the message would reach, and that what's sent holds what the pipeline holds (as the daemon's own user) or what the credential holds, so it may be refused there.
- **The tools:**
  - `list_continuum` gives each host's `connectedAs` and `mayDo`.
  - `describe_pipeline` gives each module's `needs`, and `denied` among its counts.
  - A refused host's status says why.
  - `inject_message`'s description names `meep.daemon.inject` and what an injected message holds.
- **The simulated host** has permissions in place of capabilities, counts denials as Meep2 does (emitted, not received), and gates three demo modules: orders' Save (`WriteOrders` and `meep.files.write`, refusing 3%), its Reply, and warehouse's Warehouse.
- **Also fixed:** the one warning `main` had (`CanvasLook` capturing `UserDefaults` in a `@Sendable` closure).

![A fully gated module: "needs ReadNotes" on the tile, and its denials in red beside its rate](images/security-denied-canvas.jpg)

![The inject composer for a credential that holds only observe: the gate on the way, and why Send is off](images/security-composer.jpg)

## Tried in the app

All against a daemon built from Meep2's `main` (fa6b467), in a temporary home (`/tmp/msy`, short for the socket's path), with the app's hosts file in a scratch folder. The real `~/.meep`, your `hosts.json` and your running Synesthesia weren't touched. To drive it beside yours, I ran a copy of the build with its own bundle ID.

- **As the daemon's own user:** "as its own user", all three permissions, nothing else changed.
- **A gated pipeline** (`WriteLine … @permission=ReadNotes` under an Interval):
  - The tile read "needs ReadNotes" and "10.0/s, 10.0/s denied" in red.
  - The table had its lock and Denied count.
  - A probe's rows read "WriteLine #2 needs ReadNotes" and opened to "Refused at WriteLine #2" with its reason.
  - `meep lsp`'s warning that ReadNotes isn't defined showed under the text.
- **A credential holding only observe** (`meep daemon client watcher`): "Connected as watcher", observe only. The subscription, counts and taps worked, and the composer said why it couldn't send.
- **Revoking it** with `meep trust revoke`: the host turned red at once, "The daemon refused watcher's credential. … Revoked: watcher's credential, serial 1, is revoked." The sheet showed the same.
- **Choosing another credential** in the sheet: its key file followed it, Connect connected as watcher2, and the sheet kept its height.
- **A key file for another key:** caught in the sheet before connecting.
- **A missing credential file:** "Synesthesia couldn't present its credential: Couldn't read …".
- **The Secure Enclave:** Make a Key made a key, from an ad-hoc-signed build. I issued its `.pub` a credential with `meep trust issue` (observe and inject), and the app connected as `synesthesia@host` with both.
- **ssh-agent:** a throwaway agent on its own socket, holding watcher2's key, signed for the live tests.
- **Over TLS to strawberry.local:**
  - A test copy of Meep2 (linux-arm64, in `~/syn-meep-test`, on port 17480) used a test CA, `listen`, `meep-names` and `client-certificate`.
  - With `required`, the live tests connected with a credential and a client certificate held in memory, and were refused, saying why, without one, with one from another CA, and with this Mac not trusting the daemon's.
  - I didn't put a test certificate in your Keychain, so the app's own TLS host ran against `client-certificate = "optional"`. It connected as `mac`, observe only, and its pipeline appeared.
  - The test copy is deleted, and the installed daemon was left running untouched.

![After the change: connected as watcher2, holding observe only, with the sheet the same height as before](images/security-credential-connected.jpg)

## Decisions made while building

- **A signed upgrade, not the connection challenge**, for `/ws`. Synesthesia can sign, so it does, as `meep` does. The challenge (`MEEP-PROOF`) is for clients that can't, so it isn't built (question 4).
- **Signing in Swift**, with no `ssh-keygen`, as `docs/clients.md` allows. A key with a passphrase goes through ssh-agent rather than Synesthesia asking for passphrases.
- **The Secure Enclave key's handle in a file**, beside the hosts file, not the Keychain: only this Mac's Enclave can use it, and a file needs no Keychain entitlement in an ad-hoc-signed build.
- **Client certificates from the Keychain only** (question 2). The live tests load a PKCS #12 file in memory (`Certificates.identity(pkcs12:password:)`), which adds nothing to a keychain.
- **A credential per host name**, `local` included, kept with the hosts in `hosts.json`. It holds paths, never key material.
- **No compatibility with older daemons:** `GET /` must answer `permissions`, as you said breaking changes are fine (question 3).
- **The lock in words** on the canvas, "needs ReadNotes", since the glyph atlas draws distance fields from fonts and 🔒 is a colour emoji. The table, hover card, probe and composer use SF Symbols' lock.
- **Refused, a status of its own**, not another kind of unreachable: the daemon answered, so the fix is the credential, not the network.

## Tests

- **The build has no warnings**, and the app builds (`scripts/build-app.sh debug`).
- **The whole suite: 344 of 344 pass** (321 before, on `main`), the live suites skipped as they are without their variables.
- **New:**
  - `CredentialsTests` (8): a credential's fields, Ed25519 and P-256. An SSHSIG laid out as `ssh-keygen`'s and verifying (CryptoKit's Ed25519 signatures are randomised, so not byte for byte), a P-256 signature. A key with a passphrase, a key for another credential, and the request headers and signature base, verified.
  - `ContractTests` (4): a gated graph and its denials, and a refusal's reasons and family, from the daemon's own replies at fa6b467. A scoped permission, and `denied` read in its place.
  - `HostStore`: TLS hosts and credentials kept, and an old `hosts.json` read.
  - `WebSocketFrameTests`: a chunked refusal joined.
  - `CredentialViewsTests` (4): the sheet the same height whatever it shows, Add Host's height and least height, a draft's key following its credential, and a wrong key caught.
- **Changed:**
  - Hello fixtures from before phase 4 are compared with the order before `denied`.
  - The simulation's invariant counts denials.
  - Capabilities became permissions.
- **Live** (skipped unless their variables are set; `CLAUDE.md` names them). Against the phase 7 daemon:
  - Every live suite that needs only a local daemon (26 tests in 12 suites, `LiveCredentialTests` among them) passed, with a credential from a file and again from ssh-agent. A stranger's credential is refused with `UnknownAuthority`, and an old signature too.
  - `LiveTLSTests`, 3 of 3, against strawberry.local.

`LiveSubscriptionTests` needs a pipeline that handles messages. One whose only module refuses everything (as `busy` above) never gets a handling-time histogram, which the test waits for.

## Found in the hand-over and Meep2

- **Totals weren't misread.** The hand-over warns that reading counts by position breaks. Synesthesia reads them by the names `hello` gives, so only `denied` was missing.
- **A refused message counts as emitted, not received.** A module that refuses everything shows "received 0, emitted 137, denied 137", so a rate drawn from what it received is 0 and its Out/s is the refusals. It's consistent with an error being something a module emits, but a drawing of "messages into this module" misses them. Synesthesia draws the denied rate beside the others (question 6).
- **`PermissionDenied`'s tap JSON** has `Gate` as the module's name and `Needed` as `{Name, Scope}` objects. The hand-over doesn't say, so I read both that and plain strings.
- **`meep trust issue` writes `.credential`**, `meep daemon client` and `ssh-keygen` write `-cert.pub`; `docs/clients.md` speaks only of the latter. Synesthesia takes both.
- **Under TLS 1.3, a daemon refusing a missing or untrusted client certificate** shows to the client as a connection closed after the handshake, or a TLS alert on the first read, not as a failed handshake. Synesthesia explains both. Meep2 can't do better while Kestrel checks the certificate after the handshake.
- **The 401 on a WebSocket upgrade** comes chunked. Worth a line in `docs/clients.md` for a client that reads it by hand, as Synesthesia does.
- **Not a problem, but worth knowing:** `meep daemon client` and `meep trust issue` issue serials from one counter, so revoking watcher's (serial 1) left watcher2 (serial 3) working, as it should.

## Not checked

- **The connection challenge** on `/ws` (Meep2's Q326): not built (question 4).
- **A security key** (`sk-ssh-ed25519`) through ssh-agent: the agent's signature is passed through as SSHSIG wants, but I've no security key to try.
- **The Keychain client certificate in the app:** I didn't import one into your Keychain. The picker lists identities, and the same TLS path was tested with one held in memory.
- **A TLS session after the daemon's settings change:** when the Pi's test daemon went from `required` to `optional`, the app's session kept failing until the app was restarted, though a new connection from the tests succeeded at once. Perhaps Network.framework kept the failed TLS session for the name; I didn't get to the bottom of it.
- **Off-screen pictures of the sheets:** `cacheDisplay` doesn't draw AppKit's form controls' text, so `CredentialViewsTests` checks heights. The pictures here are from the app.
- **The iPad:** the views are SwiftUI and shared; the Secure Enclave and Keychain work there too, but it isn't built yet.

## Not done yet

- **The verb catalogue's `checks`** (phase 6), for a verb's description in a palette (question 5).
- **Families drawn as messages:** a probe shows the pipeline's and a client's verification as described above. A drawing of a message's family, where the hand-over suggests showing them as the pipeline or the client, waits for tracers.
- **`ConnectionProof` and `Certificate` with `ProvenByTls`** in taps show as any message does, their JSON readable, with nothing of their own.
- **Removing a Secure Enclave key** Synesthesia made: it stays in `keys/` until deleted by hand.

## Questions

1. The lock on the canvas: the tile's detail line says "needs ReadNotes", since the glyph atlas can't draw 🔒. Should a gated tile also get a drawn lock, a small badge from the tile shader, like the failure flash? I'd add it: a lock reads faster than words, and the words could then shrink to the permission's name.

   **Answer:** Add it.

2. Client certificates come only from your Keychain, chosen by name. Should Synesthesia also take a PKCS #12 file, keeping its passphrase in the Keychain? I'd leave it to the Keychain: importing a `.p12` into Keychain Access is one double-click, and it keeps keys where macOS guards them.

   **Answer:** Offer to take PKCS files in the UI and keep the passphrase in the Keychain, but include a note that the user can also just double-click on the .p12 file.

   In general, I prefer user interfaces that provide tools to do as much as the app itself can do on the user's behalf. The screens for adding a connection in Synesthesia can be very intimidating to a new user, who may give up rather than perform manual steps to create or load certificates, register them with the local Meep process, and sign credentials. There can be a tabbed interface for "Auto" and "Manual" to switch between the two modes. 

4. A daemon from before phase 7 answers `capabilities`, which this branch can't read, so it shows as unreachable. strawberry.local's installed daemon may be one. Keep refusing them, as you said breaking changes are fine, or read `capabilities` as the matching permissions until every host is updated? I'd keep refusing, but say "This daemon is older than Meep2's permissions; update it" rather than a decoding error.

   **Answer:** Refuse and provide a reason message.

5. Should Synesthesia answer `/ws`'s connection challenge (`MEEP-PROOF`) too, as a fallback? I'd not: it signs the upgrade, which covers every case it has. The challenge matters for the iPad's web views, if ever.

   **Answer:** No.

6. The verb catalogue's `checks` ("meep.files.write, on each file it writes"): show them now in the verb palette's hover, or with the palette's next step? I'd do it now; it's small.

   **Answer:** Now.

7. Meep2 counts a refused message as emitted (its `PermissionDenied`) and denied, but not received. Should it count as received too, so "messages into a module" includes those it turned away? That would be a Meep2 prompt. I'd ask for it: a module's received count would then equal what reached it, as it does for every other outcome.

   **Answer:** Yes, can you add it to Meep2's docs/Design/ToDo.md?

8. A key made in the Secure Enclave is made per host, named after it. Should there be one Synesthesia key for every host instead, so one credential's key serves all, with each daemon issuing its own credential for it? I'd offer one key, made once, and let each host's settings choose it: fewer keys to issue credentials for.

   **Answer:** One key.

## After your answers

Added 29 November 2026. What each answer changed. Still on `meep-security`, not committed.

- **The build has no warnings, and the whole suite passes: 351 of 351** (344 before). Two new live suites, `LiveSetupTests` and the TLS tests, passed against a test copy on strawberry.local, which is deleted again. Its installed daemon wasn't touched.
- **1 (add the lock).** A gated tile has a padlock drawn on its face by the tile shader (`sdLock`, flag 16), in its role's colour, or the error colour while it's refusing (flag 32). It's left out when too small to read. The detail line now gives only the permissions ("WriteOrders meep.files.write").

  ![Orders' Save, gated and refusing, its lock red; Reply gated, its lock green](images/security-locks.png)
- **2 (PKCS #12, and Auto and Manual).** The host settings and Add Host have two tabs:
  - **Auto** sets the host up through SSH (`HostSetup`, in `ContinuumKit`), with what the credential should hold: observe always, inject and control if ticked. It:
    1. makes Synesthesia's key in the Secure Enclave, the first time;
    2. asks the host's `meep trust issue` for a credential for it, sending the public key on standard input and reading the credential back, so nothing is copied by hand;
    3. for a TLS host, trusts the daemon's certificate as it's first shown, as SSH trusts a host key. Since 25 December 2026 it's checked over SSH first, when the host's `meep` is 2.0.74 or later ([meep2-december.md](meep2-december.md#the-eighth-round-in-step-with-2074));
    4. for a TLS host, makes Synesthesia's client certificate the first time, keeping it and its key in your Keychain, and adds it to the host's trusted roots with `meep trust add-root`.

    Each step is a line in a box under the fields as it happens, with what failed and why if one does. A host reached through SSH as the daemon's own user needs none of this, and Auto says so; a tick ("The SSH user isn't the daemon's own") asks for a credential anyway. Setting a host up again reuses everything it made.
  - **Manual** is the fields from before. The client certificate can now also be a PKCS #12 file, with its passphrase kept in your Keychain (`Passphrases`) and checked against the file when it's kept. A note says you can instead double-click the file to add it to your Keychain and choose it from the list.
  - **Both tabs share one space,** sized for the taller, so switching doesn't move the rest (tested).

  ![Auto, having set Pi test up through SSH: each step, and connected with the credential it issued, holding observe and inject](images/security-auto.jpg)
- **4 (refuse older daemons, with a reason).** A daemon that answers `capabilities` is refused, and the host says so: "This daemon (meep 1.0.0) is older than Meep2's permissions: it speaks of capabilities and tokens, not credentials. Update Meep on its machine to fa6b467 or later."
- **5 (no challenge).** Nothing to change.
- **6 (`checks` now).** `VerbEntry` reads `requires` and `checks`. The verb palette marks a verb that needs or checks a permission with a lock, and its hover text lists them: "Always needs meep.files.write. Checks meep.files.write, on each file it writes."
- **7 (count refusals as received).** Added to Meep2's `docs/Design/ToDo.md`, uncommitted, in that checkout as it is (on its branch `build-version`, beside someone's change to `Directory.Build.props`).
- **8 (one key).** Synesthesia has one key in the Secure Enclave, `keys/synesthesia.enclave` beside the hosts file, made once ("Make Synesthesia's Key") and chosen by every host that uses the Secure Enclave. Its `.pub` is beside it for issuing credentials by hand; Auto sends it for you.
- **Also:**
  - Synesthesia's client certificate has to be a CA of its own (path length 0, client authentication only), since Meep takes only a CA's certificate as a root. So whoever holds its key could sign other client certificates the daemon would admit to its TLS handshake, though each request still needs a credential.
  - A step still in progress shows an ellipsis, not a tick.
  - `meep trust issue` took 12 seconds on the Pi, most of Auto's time (prompt 10 mentions it).

### Not checked after the answers

- **Auto's last step in the app, for a TLS host:** it adds a certificate and key to your Keychain, which I didn't do to yours. Everything around it was tested live: the credential, the daemon's certificate, a client certificate made the same way and added as a root, connecting over mutual TLS. Only the Keychain write and reading it back weren't.
- **The verb palette's lock and hover in the app:** the catalogue's fields and the note are unit-tested; I didn't open the palette against a live `meep lsp`.
- **A PKCS #12 file in the app:** the draft and the Keychain passphrase are unit-tested, and the file is opened as the TLS tests do, but I didn't add a passphrase to your Keychain.
