#if os(macOS)
import AppKit
import Credentials
import Foundation
import MeepClient
import SwiftUI
import Testing
import Transport
@testable import ContinuumKit
@testable import SynesthesiaUI

/// The credential settings, drawn in a window off screen as AppKit draws forms. With `SYNESTHESIA_SNAPSHOTS` set to a
/// folder, each state is saved there as a PNG.
@MainActor
struct CredentialViewsTests {
    /// The throwaway credential CredentialsTests uses, from a test authority nothing trusts.
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("CredentialsTests/Fixtures")
    static let credential = CredentialChoice(
        certificate: fixtures.appendingPathComponent("tester-cert.pub").path, key: .file(fixtures.appendingPathComponent("tester").path)
    )

    final class Manager: HostManaging {
        var kept: CredentialChoice?
        init(_ kept: CredentialChoice?) { self.kept = kept }
        func addRemoteHost(title: String, reach: HostStore.Reach, credential: CredentialChoice?, budget: Double?) {}
        func removeHost(_ host: MeepHost) {}
        var remote: HostStore.Remote?
        func remote(for host: MeepHost) -> HostStore.Remote? { remote }
        func updateHost(_ host: MeepHost, title: String, reach: HostStore.Reach, credential: CredentialChoice?, budget: Double?) {
            remote = HostStore.Remote(name: host.name, title: title, reach: reach, budget: budget)
            kept = credential
        }
        func budgetChanged(_ host: MeepHost) {}
        var hasHosts: Bool { remote != nil }
        func credential(for host: MeepHost) -> CredentialChoice? { kept }
        func setConnection(of host: MeepHost, credential: CredentialChoice?, https: HTTPSTarget?) { kept = credential }
    }

    private func host(_ kind: MeepHost.Kind, status: MeepHost.Status) -> MeepHost {
        let host = Continuum().add(host: "lab", title: "Lab", kind: kind)
        host.status = status
        return host
    }

    /// Draws `view` in a window, waits for its checks, and returns its height, saving it as `name` when asked.
    private func draw(_ view: some View, name: String) async throws -> CGFloat {
        let controller = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: controller)
        window.setContentSize(controller.view.fittingSize)
        controller.view.layoutSubtreeIfNeeded()
        // The credential's check runs off the main actor.
        for _ in 0..<50 { try await Task.sleep(for: .milliseconds(20)) }
        controller.view.layoutSubtreeIfNeeded()
        let size = controller.view.fittingSize
        if let folder = ProcessInfo.processInfo.environment["SYNESTHESIA_SNAPSHOTS"] {
            window.setContentSize(size)
            controller.view.layoutSubtreeIfNeeded()
            if let bitmap = controller.view.bitmapImageRepForCachingDisplay(in: controller.view.bounds) {
                controller.view.cacheDisplay(in: controller.view.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
            }
        }
        window.close()
        return size.height
    }

    /// Sized for the tallest state (the user's notes): the sheet is the same height whether it presents a credential
    /// or not, and whatever the daemon last said.
    @Test func theCredentialSheetKeepsItsHeightWhateverItShows() async throws {
        let refused = host(.local(socketPath: "/tmp/x"), status: .refused("The daemon refused tester's credential. The request's credential didn't verify.\nUnknownAuthority: tester's credential was issued by SHA256:gcyB…, which this machine doesn't trust to issue credentials."))
        let own = try await draw(HostCredentialSheet(host: host(.local(socketPath: "/tmp/x"), status: .connecting), manager: Manager(nil)), name: "credential-own-user")
        let presenting = try await draw(HostCredentialSheet(host: refused, manager: Manager(Self.credential)), name: "credential-refused")
        #expect(abs(own - presenting) < 1, "\(own) against \(presenting)")
        // Auto and Manual share one space, sized for the taller, so a TLS host's sheet, on either tab, is the same height too.
        let tlsHost = host(.https(HTTPSTarget(address: "https://strawberry.local:17480")), status: .connecting)
        let manual = try await draw(HostCredentialSheet(host: tlsHost, manager: Manager(Self.credential)), name: "credential-tls-manual")
        let auto = try await draw(HostCredentialSheet(host: tlsHost, manager: Manager(nil)), name: "credential-tls-auto")
        #expect(abs(manual - presenting) < 1)
        #expect(abs(auto - presenting) < 1)
    }

    @Test func addingAHostIsTheSameHeightThroughSSHOrOverTLS() async throws {
        let height = try await draw(AddHostForm(manager: Manager(nil)), name: "add-host")
        #expect(height <= 640)
        // It can give way to a small window, its fields scrolling, so its buttons stay in sight.
        let least = NSHostingController(rootView: AddHostForm(manager: Manager(nil))).sizeThatFits(in: CGSize(width: 540, height: 0))
        #expect(least.height <= 360)
    }

    /// This Computer, Through SSH and Over TLS share one space, and editing a host is the same sheet.
    @Test func thisComputersTabIsTheSameSheetAndOpensWhenADaemonIsFound() async throws {
        let meeps = LocalDaemon(user: "meep", meepHome: "/Users/meep/.meep", executable: "/usr/local/lib/meep/meep", arguments: ["--socket-group", "meep"], service: "system/io.github.cwenham.meep")
        let found = LocalDaemonCheck(daemon: meeps, socket: .shared(group: "meep"), group: "meep", isMember: false, credentials: [Self.credential])
        let local = try await draw(AddHostForm(manager: Manager(nil), found: [found]), name: "add-host-this-computer")
        let ssh = try await draw(AddHostForm(manager: Manager(nil), found: []), name: "add-host-ssh")
        // On the first run it opens on This Computer, saying what it found, even when that's nothing.
        let first = try await draw(AddHostForm(manager: Manager(nil), startsOnThisComputer: true, found: []), name: "add-host-first-run")
        #expect(abs(first - ssh) < 1)
        #expect(abs(local - ssh) < 1, "\(local) against \(ssh)")
        #expect(AddHostForm.plan(found).contains("Put you in the group meep"))
        #expect(AddHostForm.plan(found).contains("Try your credential"))
        let manager = Manager(Self.credential)
        let lab = host(.remote(SSHTarget(destination: "pi@lab", port: 2222)), status: .connected)
        manager.remote = HostStore.Remote(name: "lab", title: "Lab", reach: .ssh(SSHTarget(destination: "pi@lab", port: 2222)), budget: 64_000)
        let edited = try await draw(AddHostForm(manager: manager, editing: lab), name: "edit-host")
        #expect(abs(edited - ssh) < 1)
    }

    @Test func aDraftKeepsWhatsChosenAndFindsTheKeyBesideTheCredential() {
        var draft = CredentialDraft(Self.credential)
        #expect(draft.presents)
        #expect(draft.choice == Self.credential)
        draft.keyFile = ""
        // `meep daemon client` puts the key beside its -cert.pub.
        #expect(draft.choice?.key == .file(Self.fixtures.appendingPathComponent("tester").path))
        draft.kind = .agent
        #expect(draft.choice?.key == .agent(socket: nil))
        draft.presents = false
        #expect(draft.choice == nil)
        #expect(draft.isComplete)
    }

    @Test func aPKCS12FileIsKeptAsAFileAndAKeychainCertificateByItsFingerprint() {
        var draft = HTTPSDraft(HTTPSTarget(address: "https://pi.local:7380", clientCertificate: "ab12", clientCertificateName: "Me"))
        #expect(!draft.usesFile)
        #expect(draft.target?.clientCertificate == "ab12")
        draft.clientCertificate = HTTPSDraft.fromFile
        draft.clientCertificateFile = "~/me.p12"
        #expect(draft.target?.clientCertificate == nil)
        #expect(draft.target?.clientCertificateFile == "~/me.p12")
        #expect(HTTPSDraft(draft.target).usesFile)
    }

    @Test func autoCanLeaveTheAddressForTheDaemonToGive() async throws {
        var draft = HTTPSDraft()
        #expect(draft.autoTarget?.address == "" && draft.target == nil, "Manual still needs one")
        draft.address = "https://pi.local:7380"
        #expect(draft.autoTarget == draft.target && draft.target != nil)
        draft.address = "pi.local"
        #expect(draft.autoTarget == nil, "one that's typed has to be an address")
        let form = Form { HTTPSFields(draft: .constant(HTTPSDraft()), addressOnly: true, findsAddress: true) }.formStyle(.grouped).frame(width: 540)
        #expect(try await draw(form, name: "tls-auto-address") > 40)
    }

    @Test func autoAsksForWhatTheCredentialShouldHold() {
        var auto = AutoDraft(SSHTarget(destination: "pi@lab", meepCommand: "MEEP_HOME=~/m meep"))
        #expect(auto.permissions == [.observe])
        auto.control = true
        #expect(auto.permissions == [.observe, .control])
        auto.state = true
        #expect(auto.permissions.names.last == "meep.state.read")
        auto.state = false
        #expect(auto.target()?.meepCommand == "MEEP_HOME=~/m meep")
        auto.destination = " "
        #expect(auto.target() == nil)
    }

    @Test func aCredentialIsCheckedBeforeItsPresented() async {
        guard case .read(let summary) = await CredentialCheck.of(CredentialDraft(Self.credential)) else {
            Issue.record("It wasn't read.")
            return
        }
        #expect(summary.keyID == "tester")
        #expect(summary.keyFound)
        var other = CredentialDraft(Self.credential)
        other.keyFile = Self.fixtures.appendingPathComponent("tester-p256").path
        guard case .read(let mismatched) = await CredentialCheck.of(other) else {
            Issue.record("It wasn't read.")
            return
        }
        #expect(!mismatched.keyFound)
        #expect(mismatched.key?.contains("another key") == true)
    }
}
#endif
