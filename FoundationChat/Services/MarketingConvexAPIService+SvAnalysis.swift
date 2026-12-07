import Foundation

// MARK: - SV Analysis (read-only)

/// The web Site Visit Analysis page's two reads. Same Bearer header as every
/// other `/api/marketing/...` call. The status is read here (like
/// `getCpStaffTracks`) so a 403 can say "no access"; a 401 still goes through
/// the app's usual session-expired path (`SessionInvalidationBus`).
extension MarketingConvexAPIService {
    /// GET /api/marketing/siteVisits/analysis/summary?date=YYYY-MM-DD[&projectId=]
    static func getSvAnalysisSummary(token: String, date: String, projectId: String?) async throws -> SvAnalysisSummary {
        let data = try await svAnalysisGet(
            path: "/api/marketing/siteVisits/analysis/summary",
            token: token,
            queryItems: SvAnalysisRules.summaryQuery(date: date, projectId: projectId)
        )
        let summary: SvAnalysisSummary
        do {
            summary = try await BackgroundJSONDecoder.decode(SvAnalysisSummary.self, from: data)
        } catch {
            throw SvAnalysisFailure.failed
        }
        guard summary.success else { throw SvAnalysisFailure.failed }
        return summary
    }

    /// GET /api/marketing/siteVisits/analysis/list?date=…[&projectId=][&bucket=][&avpKey=][&limit=]
    static func getSvAnalysisList(
        token: String,
        date: String,
        projectId: String?,
        bucket: SvAnalysisBucket?,
        avpKey: String?,
        limit: Int
    ) async throws -> SvAnalysisListPage {
        let data = try await svAnalysisGet(
            path: "/api/marketing/siteVisits/analysis/list",
            token: token,
            queryItems: SvAnalysisRules.listQuery(
                date: date, projectId: projectId, bucket: bucket, avpKey: avpKey, limit: limit
            )
        )
        let page: SvAnalysisListPage
        do {
            page = try await BackgroundJSONDecoder.decode(SvAnalysisListPage.self, from: data)
        } catch {
            throw SvAnalysisFailure.failed
        }
        guard page.success else { throw SvAnalysisFailure.failed }
        return page
    }

    private static func svAnalysisGet(path: String, token: String, queryItems: [URLQueryItem]) async throws -> Data {
        var components = URLComponents(string: "\(AppConfig.baseURL)\(path)")
        components?.queryItems = queryItems
        guard let url = components?.url else { throw SvAnalysisFailure.failed }
        // Counts change all day: never answer from the HTTP cache.
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await IssueReporter.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 {
            SessionInvalidationBus.emit(for: request, responseData: data)
        }
        if let failure = SvAnalysisFailure.forStatus(status) { throw failure }
        return data
    }
}
