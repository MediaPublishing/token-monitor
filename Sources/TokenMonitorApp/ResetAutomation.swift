import Combine
import Foundation
import TokenMonitorCore
import WebKit

@MainActor
final class ResetAutomation: ObservableObject {
    static let shared = ResetAutomation()
    private static let key = "useFreeResetsBeforeExpiry"
    @Published private(set) var enabled: Bool
    @Published private(set) var messages: [UUID: String] = [:]
    private var pending: [UUID: BankedResetGroup] = [:]
    private var reread = Set<UUID>()
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: Self.key)
    }

    func setEnabled(_ value: Bool) {
        defaults.set(value, forKey: Self.key)
        enabled = value
        messages.removeAll()
    }

    func needsVerification(_ id: UUID) -> Bool { reread.remove(id) != nil }

    func forget(_ id: UUID) {
        pending.removeValue(forKey: id)
        messages.removeValue(forKey: id)
        reread.remove(id)
    }

    func check(_ snapshot: ServiceSnapshot, id: UUID, webView: WKWebView) async {
        guard enabled, !Task.isCancelled else { return }
        if let previous = pending.removeValue(forKey: id) {
            let gone = snapshot.bankedResets.map { inventory in
                !inventory.groups.contains { $0.id == previous.id }
            } ?? false
            messages[id] = gone ? "Reset no longer listed. Check your limits." : "Use not confirmed. Review manually."
            return
        }
        let now = Date()
        guard let offer = ResetRedemption.candidate(snapshot, now: now), let expiry = offer.expiresAt else {
            if let inventory = snapshot.bankedResets, inventory.availableGroups(at: now).contains(where: {
                ($0.expiresAt?.timeIntervalSince(now) ?? .infinity) <= ResetRedemption.lead
            }) { messages[id] = "No eligible, unambiguous reset. Review manually." }
            else { messages[id] = nil }
            return
        }
        let key = "lastFreeResetAttempt." + id.uuidString
        guard defaults.double(forKey: key) < expiry.timeIntervalSince1970 else {
            messages[id] = "Already attempted. Review manually."
            return
        }
        func act(_ phase: String) async -> Bool {
            guard enabled, !Task.isCancelled, Date() < expiry,
                  ResetRedemption.candidate(snapshot, now: .now) == offer else { return false }
            let result = try? await webView.callAsyncJavaScript(Self.script, arguments: [
                "phase": phase, "claude": snapshot.service == .claude, "title": offer.title,
                "expiry": offer.expiryText, "deadline": expiry.timeIntervalSince1970 * 1000
            ], in: nil, contentWorld: .defaultClient)
            return result as? Bool == true
        }
        guard await act("inspect"), enabled, !Task.isCancelled,
              defaults.double(forKey: key) < expiry.timeIntervalSince1970 else {
            messages[id] = "Free reset button not verified. Review manually."
            return
        }
        // Write before the first click. A timeout or restart must not spend a second grant.
        defaults.set(expiry.timeIntervalSince1970, forKey: key)
        messages[id] = "Use not confirmed. Review manually."
        guard await act("open") else { return }
        pending[id] = offer
        reread.insert(id)
        try? await Task.sleep(for: .milliseconds(700))
        if await act("confirm") { try? await Task.sleep(for: .seconds(1)) }
    }

    // Isolated JS world; no page-supplied selectors, general confirmation or purchase actions.
    static let script = #"""
    const allowed = claude ? "https://claude.ai/settings/usage" : "https://chatgpt.com/codex/cloud/settings/usage";
    if (location.origin + location.pathname.replace(/\/$/, "") !== allowed ||
        deadline <= Date.now() || deadline - Date.now() > 300000) return false;
    const visible = n => n.getClientRects().length > 0 && !n.closest('[hidden],[inert],[aria-hidden=true]') &&
      getComputedStyle(n).visibility === "visible";
    const text = s => s.trim().replace(/\s+/g, " ").toLowerCase();
    const paid = /[$€£¥]|\b(buy|pay|paid|purchase|price|checkout|credits?|subscribe|usd|eur|gbp|chf|kostenpflichtig|kaufen|bezahlen|guthaben)\b/i;
    const titles = {
      "Full reset": ["full reset","vollständiger reset","vollständige zurücksetzung"],
      "Weekly reset": ["weekly reset","weekly limit reset","wöchentlicher reset"],
      "5-hour reset": ["5-hour reset","5 hour reset","5-hour limit reset","five-hour reset","five-hour limit reset","5-stunden-reset"],
      "Fable reset": ["fable limit reset","fable reset","fable-limit-reset"]
    };
    const matching = titles[title];
    if (!matching) return false;
    const actions = claude ? ["reset for free","kostenlos zurücksetzen"] :
      ["use reset","reset verwenden","zurücksetzung verwenden"];
    const buttons = root => [...root.querySelectorAll("button")].filter(n => visible(n) &&
      !n.disabled && !n.form && n.getAttribute("aria-disabled") !== "true" &&
      actions.includes(text(n.innerText)) && !paid.test(n.getAttribute("aria-label") || ""));
    const dialogs = [...document.querySelectorAll('dialog[open],[role=dialog],[role=alertdialog]')].filter(visible);
    const matchesOffer = (body, requireExpiry) => {
      if (body.length > 600 || paid.test(body)) return false;
      const lines = body.split("\n").map(text);
      const names = lines.filter(s => Object.values(titles).flat().includes(s));
      const dates = lines.filter(s => /\b(expires|verfällt|ablauf|gültig bis)\b/i.test(s));
      return names.length === 1 && matching.includes(names[0]) &&
        ((!requireExpiry && !dates.length) || (dates.length === 1 && dates[0] === text(expiry)));
    };
    if (phase === "confirm") {
      if (dialogs.length !== 1) return false;
      const dialog = dialogs[0], candidates = buttons(dialog);
      if (candidates.length !== 1 || !matchesOffer(dialog.innerText, false)) return false;
      candidates[0].click();
      return true;
    }
    if (dialogs.length) return false;
    const candidates = buttons(document).filter(button => {
      let parent = button.parentElement;
      for (let i=0; parent && i<6; i++, parent=parent.parentElement) {
        const body = parent.innerText || "";
        if (body.length > 600 || paid.test(body)) return false;
        if (matchesOffer(body, true)) return buttons(parent).length === 1;
      }
      return false;
    });
    if (candidates.length !== 1) return false;
    if (phase === "open") candidates[0].click();
    return true;
    """#
}
