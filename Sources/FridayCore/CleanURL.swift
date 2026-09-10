import Foundation

/// Strips tracking parameters from URLs.
///
/// The list covers the parameters that identify *you* or the campaign that sent
/// you, and deliberately not ones that identify the content. Removing `v` from
/// a YouTube link or `q` from a search would break it, so only known trackers
/// are touched and anything unrecognised is left alone.
public enum CleanURL {
    /// Exact parameter names to remove.
    private static let trackers: Set<String> = [
        // Google Analytics / Urchin
        "utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content",
        "utm_id", "utm_name", "utm_cid", "utm_reader", "utm_swu",
        // Click identifiers
        "gclid", "gclsrc", "dclid", "gbraid", "wbraid",
        "fbclid", "msclkid", "twclid", "ttclid", "yclid",
        "igshid", "igsh", "si", "share_id",
        // Mail and campaign tools
        "mc_cid", "mc_eid", "mkt_tok", "vero_id", "vero_conv",
        "_hsenc", "_hsmi", "hsCtaTracking", "oly_anon_id", "oly_enc_id",
        // Retailers and social
        "ref_src", "ref_url", "spm", "scm", "pd_rd_r", "pd_rd_w", "pd_rd_wg",
        "psc", "_encoding", "smid", "th",
        // Misc analytics
        "icid", "trk", "trkCampaign", "cmpid", "campaign_id", "s_kwcid",
        "at_medium", "at_campaign", "wickedid", "rb_clickid"
    ]

    /// Prefixes whose whole family is tracking.
    private static let trackerPrefixes = ["utm_", "pk_", "piwik_", "matomo_", "hsa_"]

    /// Returns the cleaned URL, or nil when there was nothing to remove.
    public static func clean(_ string: String) -> String? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let items = components.queryItems,
              !items.isEmpty else { return nil }

        let kept = items.filter { !isTracker($0.name) }
        guard kept.count != items.count else { return nil }

        var cleaned = components
        cleaned.queryItems = kept.isEmpty ? nil : kept
        guard let result = cleaned.url?.absoluteString else { return nil }
        return result == trimmed ? nil : result
    }

    private static func isTracker(_ name: String) -> Bool {
        let lower = name.lowercased()
        if trackers.contains(lower) { return true }
        return trackerPrefixes.contains { lower.hasPrefix($0) }
    }

    /// How many parameters would be removed, for showing the user.
    public static func trackerCount(in string: String) -> Int {
        guard let components = URLComponents(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
              let items = components.queryItems else { return 0 }
        return items.filter { isTracker($0.name) }.count
    }
}
