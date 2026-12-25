import Foundation

struct StaffDigitalSign: Decodable, Sendable {
    let success: Bool
    let hasSignature: Bool
    let storageId: String?
    let url: String?
    let fileName: String?
    let error: String?
}

enum MarketingConvexAPIService {
    private static let baseURL = AppConfig.baseURL
    private static let slowMutationPaths: Set<String> = [
        "/api/marketing/clientPlaceVisits/create",
        "/api/marketing/clientPlaceVisits/markClientMet",
        "/api/marketing/clientPlaceVisits/setOutcome",
        "/api/marketing/clientPlaceVisits/joint-arrival-preflight",
        "/api/marketing/clientPlaceVisits/joint-participant-ready",
        "/api/marketing/clientPlaceVisits/joint-submit-review",
        "/api/marketing/clientPlaceVisits/joint-complete-review"
    ]

    private struct NewClientDuplicateResponse: Decodable {
        let code: String?
        let error: String?
        let client: BookingClientProfile?
    }

    private struct NormalizedAPIErrorResponse: Decodable {
        let code: String?
        let error: String?
        let fieldErrors: [String: String]?
        let correlationId: String?
        let requiredRadiusMeters: Double?
        let maximumAccuracyMeters: Double?
        let maximumLocationAgeMs: Int64?
    }

    // MARK: - Response wrappers

    private struct MyLoansResponse: Decodable {
        let success: Bool
        let active: [ConvexLoanData]?
        let previous: [ConvexLoanData]?
        let pending: [ConvexLoanData]?
        let error: String?
    }

    private struct LoanDetailResponse: Decodable {
        let success: Bool
        let loan: ConvexLoanData?
        let error: String?
    }

    private struct LoanRepaymentsResponse: Decodable {
        let success: Bool
        let repayments: [ConvexLoanRepaymentData]?
        let error: String?
    }

    private struct MarketingProjectsResponse: Decodable {
        let success: Bool
        let projects: [MarketingProject]?
        let error: String?
    }

    private struct LayoutMapsResponse: Decodable {
        let success: Bool
        let maps: [LayoutMapProject]?
        let error: String?
    }

    private struct MarketingProjectResponse: Decodable {
        let success: Bool
        let project: MarketingProject?
        let error: String?
    }

    private struct CreateMarketingProjectRequest: Encodable {
        let name: String
        let description: String?
        let status: String
        let startDate: String
        let endDate: String
        let budget: Double?
    }

    private struct InventoryUnitsResponse: Decodable {
        let success: Bool
        let units: [InventoryUnit]?
        let error: String?
    }

    private struct InventoryUnitResponse: Decodable {
        let success: Bool
        let unit: InventoryUnit?
        let error: String?
    }

    private struct InventoryLayoutResponse: Decodable {
        let success: Bool
        let units: [InventoryUnit]?
        let error: String?
    }

    private struct TelecallerLeadSearchResponse: Decodable {
        let success: Bool
        let total: Int?
        let leads: [TelecallerLeadSearchData]?
        let error: String?
    }

    private struct ClientByPhoneResponse: Decodable {
        let success: Bool
        let client: BookingClientProfile?
        let error: String?
    }

    private struct BookingConversionPrefillResponse: Decodable {
        let success: Bool
        let prefill: BookingConversionPrefill?
        let error: String?
    }

    private struct BookingExchangeSourcesResponse: Decodable {
        let success: Bool
        let bookings: [BookingExchangeSource]?
        let error: String?
    }

    private struct PincodeResponse: Decodable {
        let postOffices: [PincodeOffice]?

        enum CodingKeys: String, CodingKey {
            case postOffices = "PostOffice"
        }
    }

    private struct PincodeOffice: Decodable {
        let name: String?
        let district: String?
        let state: String?

        enum CodingKeys: String, CodingKey {
            case name = "Name"
            case district = "District"
            case state = "State"
        }
    }

    private struct CreateBookingResponse: Decodable {
        let success: Bool
        let id: String?
        let error: String?
    }

    private struct BookingsResponse: Decodable {
        let success: Bool
        let total: Int?
        let bookings: [AppBooking]?
        let error: String?
    }

    private struct BookingResponse: Decodable {
        let success: Bool
        let booking: AppBooking?
        let error: String?
    }

    private struct BaseMutationResponse: Decodable {
        let success: Bool
        let error: String?
        let revisit: CpRevisitInfo?
        let followUpTaskId: String?
    }

    private struct InventoryUnitIdRequest: Encodable {
        let id: String
    }

    private struct IdRequest: Encodable {
        let id: String
    }

    private struct RejectLoanRequest: Encodable {
        let id: String
        let reason: String
    }

    private struct ApproveLoanRequest: Encodable {
        let id: String
        let eSignatureId: String?
    }

    private struct DigitalSignRequest: Encodable {
        let storageId: String
        let fileName: String?
    }

    private struct RejectBookingRequest: Encodable {
        let reason: String
    }

    /// The out-of-geofence reason, plus where the phone was when it was given
    /// so the web CP flow shows "More than 300 m: YES" and the reason
    /// immediately (Android parity). The position fields are optional and an
    /// older backend simply ignores them.
    private struct CpGeofenceRemarkRequest: Encodable {
        let id: String
        let remark: String
        let lat: Double?
        let lng: Double?
        let distanceMeters: Double?
    }

    private struct CpApprovalRejectRequest: Encodable {
        let id: String
        let remark: String
    }

    private struct CancelCpVisitRequest: Encodable {
        let id: String
        let reason: String?
    }

    private struct CpApprovalsResponse: Decodable {
        let success: Bool
        let items: [CpApprovalItem]?
        let error: String?
    }

    private struct EmptyRequest: Encodable {}

    private struct CreateLoanRequest: Encodable {
        let staffId: String?
        let nomineeStaffId: String?
        let nominee1Id: String?
        let nominee1Name: String?
        let nominee2Id: String?
        let nominee2Name: String?
        let loanAmount: Double?
        let interestType: String?
        let disbursedDate: String?
        let repaymentStartMonth: String?
        let tenureMonths: Double?
        let submittedDocument: String?
        let originalDocument: String?
        let purpose: String?
        let notes: String?
        // Salary advance only, "yyyy-MM". nil is left out of the JSON.
        var advanceMonth: String? = nil
    }

    private struct CreateSalaryAdvanceRequest: Encodable {
        let amount: Double
        let purpose: String?
    }

    private struct LoanMutationResponse: Decodable {
        let success: Bool
        let id: String?
        let loanId: String?
        let error: String?
    }

    struct LoanWorkflowStep: Decodable, Sendable {
        let stepOrder: Int?
        let name: String?
        let approverType: String?
        let approverRole: String?
        let approverDesignation: String?
        let resolvedStaffName: String?
        let status: String?
        let actedByName: String?
        let actedAt: String?
    }

    private struct LoanWorkflowDetails: Decodable {
        let steps: [LoanWorkflowStep]?
    }

    private struct LoanWorkflowResponse: Decodable {
        let success: Bool
        let workflow: LoanWorkflowDetails?
    }

    struct LoansPage: Sendable {
        let active: [AppLoan]
        let previous: [AppLoan]
    }

    // MARK: - Loans

    static func getMyLoans(token: String, staffId: String? = nil) async throws -> LoansPage {
        var items: [URLQueryItem] = []
        if let staffId, !staffId.isEmpty {
            items.append(URLQueryItem(name: "staffId", value: staffId))
        }
        let data = try await get(path: "/api/hr/loans/my", token: token, queryItems: items)
        let wrapper = try await decode(MyLoansResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to load loans") }
        let active = AppLoanMapper.mapLoanList(wrapper.pending ?? [], status: .pending)
            + AppLoanMapper.mapLoanList(wrapper.active ?? [], status: .active)
        let previous = AppLoanMapper.mapLoanList(wrapper.previous ?? [], status: .repaid)
        return LoansPage(active: active, previous: previous)
    }

    static func getPendingLoanApprovals(token: String) async throws -> [AppLoan] {
        let data = try await get(path: "/api/hr/loans/pending-approvals", token: token)
        let wrapper = try await decode(MyLoansResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to load pending approvals") }
        return AppLoanMapper.mapLoanList(wrapper.pending ?? [], status: .pending)
            + AppLoanMapper.mapLoanList(wrapper.active ?? [], status: .pending)
            + AppLoanMapper.mapLoanList(wrapper.previous ?? [], status: .repaid)
    }

    static func getLoanDetail(token: String, id: String, mappedStatus: AppLoanStatus) async throws -> AppLoan {
        let data = try await get(
            path: "/api/hr/loans/get",
            token: token,
            queryItems: [URLQueryItem(name: "id", value: id)]
        )
        let wrapper = try await decode(LoanDetailResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to load loan") }
        guard let loan = wrapper.loan else { throw MarketingAPIError.server("Loan not found") }
        return AppLoanMapper.fromRemote(loan, mappedStatus: mappedStatus)
    }

    static func getLoanRepayments(token: String, loanId: String) async throws -> [ConvexLoanRepaymentData] {
        let data = try await get(
            path: "/api/hr/loans/repayments",
            token: token,
            queryItems: [URLQueryItem(name: "loanId", value: loanId)]
        )
        let wrapper = try await decode(LoanRepaymentsResponse.self, from: data)
        guard wrapper.success else {
            throw MarketingAPIError.server(wrapper.error ?? "Failed to load repayments")
        }
        return wrapper.repayments ?? []
    }

    static func getLoanWorkflow(token: String, loanId: String) async throws -> [LoanWorkflowStep] {
        let data = try await get(
            path: "/api/hr/loans/workflow",
            token: token,
            queryItems: [URLQueryItem(name: "loanId", value: loanId)]
        )
        let wrapper = try await decode(LoanWorkflowResponse.self, from: data)
        guard wrapper.success else { return [] }
        return (wrapper.workflow?.steps ?? [])
            .filter { ($0.stepOrder ?? 0) > 0 }
            .sorted { ($0.stepOrder ?? 0) < ($1.stepOrder ?? 0) }
    }

    @discardableResult
    static func createLoanRequest(
        token: String,
        staffId: String?,
        nomineeStaffId: String?,
        nominee1Id: String? = nil,
        nominee1Name: String? = nil,
        nominee2Id: String? = nil,
        nominee2Name: String? = nil,
        loanAmount: Double,
        interestType: String? = nil,
        disbursedDate: String? = nil,
        repaymentStartMonth: String,
        tenureMonths: Int,
        submittedDocument: String,
        purpose: String,
        notes: String? = nil
    ) async throws -> String {
        let request = CreateLoanRequest(
            staffId: staffId,
            nomineeStaffId: nomineeStaffId,
            nominee1Id: nominee1Id,
            nominee1Name: nominee1Name,
            nominee2Id: nominee2Id,
            nominee2Name: nominee2Name,
            loanAmount: loanAmount,
            interestType: interestType,
            disbursedDate: disbursedDate,
            repaymentStartMonth: repaymentStartMonth,
            tenureMonths: Double(tenureMonths),
            submittedDocument: submittedDocument,
            originalDocument: submittedDocument,
            purpose: purpose,
            notes: notes
        )
        let data = try await post(path: "/api/hr/loans/apply", token: token, body: request)
        let wrapper = try await decode(LoanMutationResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to submit loan request") }
        return wrapper.id ?? wrapper.loanId ?? ""
    }

    @discardableResult
    static func createSalaryAdvanceRequest(
        token: String,
        amount: Double,
        purpose: String?,
        advanceMonth: String? = nil
    ) async throws -> String {
        let request = CreateLoanRequest(
            staffId: nil,
            nomineeStaffId: nil,
            nominee1Id: nil,
            nominee1Name: nil,
            nominee2Id: nil,
            nominee2Name: nil,
            loanAmount: amount,
            interestType: "Salary Advance",
            disbursedDate: nil,
            repaymentStartMonth: nil,
            tenureMonths: nil,
            submittedDocument: nil,
            originalDocument: nil,
            purpose: purpose?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? purpose : "Salary Advance",
            notes: nil,
            advanceMonth: advanceMonth
        )
        let data = try await post(path: "/api/hr/loans/apply", token: token, body: request)
        let wrapper = try await decode(LoanMutationResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to submit salary advance") }
        return wrapper.id ?? wrapper.loanId ?? ""
    }

    static func cancelLoan(token: String, id: String) async throws {
        let data = try await post(path: "/api/hr/loans/cancel", token: token, body: IdRequest(id: id))
        let wrapper = try await decode(BaseMutationResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to cancel loan") }
    }

    static func approveLoan(token: String, id: String, eSignatureId: String? = nil) async throws {
        let data = try await post(
            path: "/api/hr/loans/approve",
            token: token,
            body: ApproveLoanRequest(id: id, eSignatureId: eSignatureId)
        )
        let wrapper = try await decode(BaseMutationResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to approve loan") }
    }

    static func getDigitalSign(token: String) async throws -> StaffDigitalSign {
        let data = try await get(path: "/api/hr/staff/digital-sign", token: token)
        let wrapper = try await decode(StaffDigitalSign.self, from: data)
        guard wrapper.success else {
            throw MarketingAPIError.server(wrapper.error ?? "Failed to load digital signature")
        }
        return wrapper
    }

    static func saveDigitalSign(token: String, storageId: String, fileName: String) async throws {
        let data = try await post(
            path: "/api/hr/staff/digital-sign",
            token: token,
            body: DigitalSignRequest(storageId: storageId, fileName: fileName)
        )
        let wrapper = try await decode(StaffDigitalSign.self, from: data)
        guard wrapper.success else {
            throw MarketingAPIError.server(wrapper.error ?? "Failed to save digital signature")
        }
    }

    static func digitalSignPreviewURL(_ signature: StaffDigitalSign) -> URL? {
        if let storageId = signature.storageId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !storageId.isEmpty {
            return MobileStorageService.fileURL(storageId: storageId)
        }
        guard let rawURL = signature.url?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawURL.isEmpty else { return nil }
        return URL(string: rawURL)
    }

    static func rejectLoan(token: String, id: String, reason: String = "Rejected by approver") async throws {
        let data = try await post(path: "/api/hr/loans/reject", token: token, body: RejectLoanRequest(id: id, reason: reason))
        let wrapper = try await decode(BaseMutationResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to reject loan") }
    }

    // MARK: - Projects / Inventory

    static func getMarketingProjects(token: String) async throws -> [MarketingProject] {
        let data = try await get(path: "/api/marketing/projects", token: token)
        let wrapper: MarketingProjectsResponse
        do {
            wrapper = try await BackgroundJSONDecoder.decode(
                MarketingProjectsResponse.self,
                from: data
            )
        } catch {
            throw MarketingAPIError.decoding(error)
        }
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to load projects") }
        return wrapper.projects ?? []
    }

    static func getMarketingProject(token: String, id: String) async throws -> MarketingProject {
        let data = try await get(
            path: "/api/projects/get",
            token: token,
            queryItems: [URLQueryItem(name: "id", value: id)],
            cachePolicy: .reloadIgnoringLocalCacheData
        )
        let wrapper = try await decode(MarketingProjectResponse.self, from: data)
        guard wrapper.success, let project = wrapper.project else {
            throw MarketingAPIError.server(wrapper.error ?? "Failed to load project details")
        }
        return project
    }

    static func createMarketingProject(
        token: String,
        name: String,
        description: String?,
        status: String,
        startDate: String,
        endDate: String,
        budget: Double?
    ) async throws -> MarketingProject {
        let data = try await post(
            path: "/api/marketing/projects/create",
            token: token,
            body: CreateMarketingProjectRequest(
                name: name,
                description: description,
                status: status,
                startDate: startDate,
                endDate: endDate,
                budget: budget
            )
        )
        let wrapper = try await decode(MarketingProjectResponse.self, from: data)
        guard wrapper.success, let project = wrapper.project else {
            throw MarketingAPIError.server(wrapper.error ?? "Failed to create project")
        }
        return project
    }

    static func listInventoryUnits(
        token: String,
        projectId: String,
        unitType: String? = nil,
        facing: String? = nil,
        status: String? = nil
    ) async throws -> [InventoryUnit] {
        var items = [URLQueryItem(name: "projectId", value: projectId)]
        if let unitType, !unitType.isEmpty { items.append(URLQueryItem(name: "unitType", value: unitType)) }
        if let facing, !facing.isEmpty { items.append(URLQueryItem(name: "facing", value: facing)) }
        if let status, !status.isEmpty { items.append(URLQueryItem(name: "status", value: status)) }
        let data = try await get(
            path: "/api/marketing/inventory-units",
            token: token,
            queryItems: items,
            cachePolicy: .reloadIgnoringLocalCacheData
        )
        let wrapper = try await decode(InventoryUnitsResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to load units") }
        return wrapper.units ?? []
    }

    /// Loan customer (B) banks and branches: the web booking form's list.
    static func getLoanBanks(token: String) async throws -> [LoanBank] {
        let data = try await get(
            path: "/api/bookings/loan-banks",
            token: token,
            queryItems: [],
            cachePolicy: .reloadIgnoringLocalCacheData
        )
        let wrapper = try await decode(LoanBanksResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to load banks") }
        return wrapper.banks ?? []
    }

    /// Projects that have a 3D layout map and that this staff member can open.
    static func listLayoutMaps(token: String) async throws -> [LayoutMapProject] {
        let data = try await get(
            path: "/api/projects/layout-maps",
            token: token,
            cachePolicy: .reloadIgnoringLocalCacheData
        )
        let wrapper = try await decode(LayoutMapsResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to load layout maps") }
        return wrapper.maps ?? []
    }

    static func getInventoryUnit(token: String, id: String) async throws -> InventoryUnit {
        let data = try await get(
            path: "/api/marketing/inventory-units/get",
            token: token,
            queryItems: [URLQueryItem(name: "id", value: id)]
        )
        let wrapper = try await decode(InventoryUnitResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to load unit") }
        guard let unit = wrapper.unit else { throw MarketingAPIError.server("Unit not found") }
        return unit
    }

    static func holdInventoryUnit(token: String, id: String) async throws -> InventoryUnit {
        let data = try await post(
            path: "/api/marketing/inventory-units/hold",
            token: token,
            body: InventoryUnitIdRequest(id: id)
        )
        let wrapper = try await decode(InventoryUnitResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to hold unit") }
        guard let unit = wrapper.unit else { throw MarketingAPIError.server("Updated unit missing") }
        return unit
    }

    static func releaseInventoryUnit(token: String, id: String) async throws -> InventoryUnit {
        let data = try await post(
            path: "/api/marketing/inventory-units/release",
            token: token,
            body: InventoryUnitIdRequest(id: id)
        )
        let wrapper = try await decode(InventoryUnitResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to release unit") }
        guard let unit = wrapper.unit else { throw MarketingAPIError.server("Updated unit missing") }
        return unit
    }

    static func getInventoryLayout(token: String, projectId: String) async throws -> [InventoryUnit] {
        let data = try await get(
            path: "/api/marketing/inventory-units/layout",
            token: token,
            queryItems: [URLQueryItem(name: "projectId", value: projectId)]
        )
        let wrapper = try await decode(InventoryLayoutResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to load layout") }
        return wrapper.units ?? []
    }

    // MARK: - Booking / Leads

    static func searchTelecallerLeadsByPhone(token: String, phone: String) async throws -> [TelecallerLeadSearchData] {
        let data = try await get(
            path: "/api/telecaller/leads/search-by-phone",
            token: token,
            queryItems: [URLQueryItem(name: "phone", value: phone)]
        )
        let wrapper = try await decode(TelecallerLeadSearchResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Lead search failed") }
        return wrapper.leads ?? []
    }

    static func searchClientByPhone(token: String, phone: String) async throws -> BookingClientProfile? {
        let data = try await get(
            path: "/api/clients/search-by-phone",
            token: token,
            queryItems: [URLQueryItem(name: "phone", value: phone)]
        )
        let wrapper = try await decode(ClientByPhoneResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Client search failed") }
        return wrapper.client
    }

    static func getBookingPlotPrefill(
        token: String,
        plotId: String,
        bookingDate: String?
    ) async throws -> BookingPlotPrefill {
        var queryItems = [URLQueryItem(name: "plotId", value: plotId)]
        if let bookingDate, !bookingDate.isEmpty {
            queryItems.append(URLQueryItem(name: "bookingDate", value: bookingDate))
        }
        let data = try await get(
            path: "/api/bookings/plot-prefill",
            token: token,
            queryItems: queryItems
        )
        let prefill = try await decode(BookingPlotPrefill.self, from: data)
        guard prefill.success else {
            throw MarketingAPIError.server(prefill.error ?? "Plot pricing lookup failed")
        }
        return prefill
    }

    /// GET /api/bookings/visit-source — the web booking form's source
    /// auto-mapping. nil when the number has no lead / SV / CP history.
    /// Throws `BookingVisitSourceLookupFailure` for a 5xx, a network failure
    /// or an unreadable reply (the form shows Retry and blocks Send for
    /// approval); 400/401/403 throw `MarketingAPIError` as usual.
    static func getBookingVisitSource(
        token: String,
        phone: String,
        leadId: String?,
        siteVisitId: String?,
        cpVisitId: String?
    ) async throws -> BookingVisitSource? {
        struct Wrapper: Decodable {
            let success: Bool
            let source: BookingVisitSource?
            let error: String?
        }
        var queryItems = [URLQueryItem(name: "phone", value: phone)]
        for (name, value) in [("leadId", leadId), ("siteVisitId", siteVisitId), ("cpVisitId", cpVisitId)] {
            if let value, !value.isEmpty { queryItems.append(URLQueryItem(name: name, value: value)) }
        }
        var components = URLComponents(string: "\(baseURL)/api/bookings/visit-source")
        components?.queryItems = queryItems
        guard let url = components?.url else { throw MarketingAPIError.badURL }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let data: Data
        let status: Int
        do {
            let (body, response) = try await IssueReporter.data(for: request)
            data = body
            status = (response as? HTTPURLResponse)?.statusCode ?? 0
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
            throw BookingVisitSourceLookupFailure()
        }
        if status == 401 {
            SessionInvalidationBus.emit(for: request, responseData: data)
            throw MarketingAPIError.unauthorized
        }
        if (400..<500).contains(status), status != 429 {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw MarketingAPIError.server(message ?? "Request failed (\(status))")
        }
        guard (200..<300).contains(status),
              let wrapper = try? await BackgroundJSONDecoder.decode(Wrapper.self, from: data),
              wrapper.success else {
            throw BookingVisitSourceLookupFailure()
        }
        return wrapper.source
    }

    /// GET /api/bookings/gm-template-rule — which staff are on the GM / AVP
    /// IAM template (web `staff.bookingGmTemplateRule`). The server caches it.
    static func getBookingGmTemplateRule(token: String) async throws -> BookingGmTemplateRule {
        let data = try await get(path: "/api/bookings/gm-template-rule", token: token)
        let wrapper = try await decode(BookingGmTemplateRuleResponse.self, from: data)
        guard wrapper.success, let rule = wrapper.rule else {
            throw MarketingAPIError.server(wrapper.error ?? "GM list failed")
        }
        return rule
    }

    /// GET /api/bookings/client-source-options — the web's Client Source list
    /// (with the project's campaigns) and the campaign names.
    static func getBookingClientSourceOptions(
        token: String,
        projectId: String?
    ) async throws -> BookingClientSourceOptions {
        var queryItems: [URLQueryItem] = []
        if let projectId, !projectId.isEmpty {
            queryItems.append(URLQueryItem(name: "projectId", value: projectId))
        }
        let data = try await get(
            path: "/api/bookings/client-source-options",
            token: token,
            queryItems: queryItems,
            cachePolicy: .reloadIgnoringLocalCacheData
        )
        let wrapper = try await decode(BookingClientSourceOptions.self, from: data)
        guard wrapper.success else {
            throw MarketingAPIError.server(wrapper.error ?? "Client source list failed")
        }
        return wrapper
    }

    static func getBookingConversionPrefill(
        token: String,
        mobileNumber: String
    ) async throws -> BookingConversionPrefill? {
        let data = try await get(
            path: "/api/bookings/conversion-prefill",
            token: token,
            queryItems: [URLQueryItem(name: "mobileNumber", value: mobileNumber)],
            cachePolicy: .reloadIgnoringLocalCacheData
        )
        let wrapper = try await decode(BookingConversionPrefillResponse.self, from: data)
        guard wrapper.success else {
            throw MarketingAPIError.server(wrapper.error ?? "Previous booking lookup failed")
        }
        return wrapper.prefill
    }

    static func listBookingExchangeSourceCandidates(
        token: String,
        mobileNumber: String
    ) async throws -> [BookingExchangeSource] {
        let data = try await get(
            path: "/api/bookings/exchange-source-candidates",
            token: token,
            queryItems: [URLQueryItem(name: "mobileNumber", value: mobileNumber)],
            cachePolicy: .reloadIgnoringLocalCacheData
        )
        let wrapper = try await decode(BookingExchangeSourcesResponse.self, from: data)
        guard wrapper.success else {
            throw MarketingAPIError.server(wrapper.error ?? "Exchanged property lookup failed")
        }
        return wrapper.bookings ?? []
    }

    static func lookupPincode(token: String, pincode: String) async throws -> BookingPincodePrefill? {
        guard pincode.range(of: #"^\d{6}$"#, options: .regularExpression) != nil else { return nil }
        let data = try await get(
            path: "/api/pincode",
            token: token,
            queryItems: [URLQueryItem(name: "pin", value: pincode)],
            cachePolicy: .returnCacheDataElseLoad
        )
        let responses = try await decode([PincodeResponse].self, from: data)
        guard let offices = responses.first?.postOffices, !offices.isEmpty else { return nil }

        func firstValue(_ keyPath: KeyPath<PincodeOffice, String?>, excludingNA: Bool = false) -> String? {
            offices.lazy.compactMap { office -> String? in
                guard let value = office[keyPath: keyPath]?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !value.isEmpty,
                      !(excludingNA && value.caseInsensitiveCompare("NA") == .orderedSame) else { return nil }
                return value
            }.first
        }

        let locality = firstValue(\.name, excludingNA: true)?
            .replacingOccurrences(
                of: #"\s+(S\.O\.|B\.O\.|H\.O\.|GPO|HPO|SO|BO|HO)\s*$"#,
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return BookingPincodePrefill(
            locality: locality,
            district: firstValue(\.district),
            state: firstValue(\.state)
        )
    }

    static func createBooking(token: String, request: CreateBookingRequest) async throws -> String {
        let data = try await post(path: "/api/bookings", token: token, body: request)
        let wrapper = try await decode(CreateBookingResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to create booking") }
        return wrapper.id ?? ""
    }

    static func saveBookingDraft<T: Encodable>(token: String, payload: T) async throws {
        _ = try await post(path: "/api/bookings/draft/save", token: token, body: payload)
    }

    /// GET /api/bookings/draft/get — resume an in-progress booking form.
    /// Returns nil when the caller has no saved draft for `sourceKey`.
    static func getBookingDraft(token: String, sourceKey: String) async throws -> BookingDraftPayload? {
        let data = try await get(
            path: "/api/bookings/draft/get",
            token: token,
            queryItems: [URLQueryItem(name: "sourceKey", value: sourceKey)],
            cachePolicy: .reloadIgnoringLocalCacheData
        )
        let wrapper = try await decode(BookingDraftGetResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to load draft") }
        return wrapper.draft
    }

    static func clearBookingDraft(token: String, sourceKey: String = "walk_in") async throws {
        struct ClearDraftRequest: Encodable {
            let sourceKey: String
        }
        _ = try await post(path: "/api/bookings/draft/clear", token: token, body: ClearDraftRequest(sourceKey: sourceKey))
    }

    static func listBookings(
        token: String,
        status: String? = nil,
        query: String? = nil,
        projectId: String? = nil,
        plotId: String? = nil,
        fromDate: String? = nil,
        toDate: String? = nil,
        pageSize: Int? = nil
    ) async throws -> [AppBooking] {
        var items: [URLQueryItem] = []
        if let status, !status.isEmpty, status != "all" {
            items.append(URLQueryItem(name: "status", value: status))
        }
        if let query, !query.isEmpty {
            items.append(URLQueryItem(name: "search", value: query))
        }
        if let projectId, !projectId.isEmpty { items.append(URLQueryItem(name: "projectId", value: projectId)) }
        if let plotId, !plotId.isEmpty { items.append(URLQueryItem(name: "plotId", value: plotId)) }
        if let fromDate, !fromDate.isEmpty { items.append(URLQueryItem(name: "fromDate", value: fromDate)) }
        if let toDate, !toDate.isEmpty { items.append(URLQueryItem(name: "toDate", value: toDate)) }
        if let pageSize { items.append(URLQueryItem(name: "pageSize", value: String(pageSize))) }
        let data = try await get(path: "/api/marketing/bookings/my", token: token, queryItems: items)
        let wrapper = try await decode(BookingsResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to load bookings") }
        return wrapper.bookings ?? []
    }

    static func getBooking(token: String, id: String) async throws -> AppBooking {
        let data = try await get(path: "/api/bookings/\(pathComponent(id))", token: token)
        let wrapper = try await decode(BookingResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to load booking") }
        guard let booking = wrapper.booking else { throw MarketingAPIError.server("Booking not found") }
        return booking
    }

    static func updateBooking(token: String, request: UpdateBookingRequest) async throws {
        let data = try await patch(path: "/api/bookings/\(pathComponent(request.id))", token: token, body: request)
        let wrapper = try await decode(BaseMutationResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to update booking") }
    }

    static func approveBooking(token: String, id: String) async throws {
        let data = try await post(path: "/api/bookings/\(pathComponent(id))/approve", token: token, body: EmptyRequest())
        let wrapper = try await decode(BaseMutationResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to approve booking") }
    }

    static func rejectBooking(token: String, id: String, reason: String) async throws {
        let data = try await post(path: "/api/bookings/\(pathComponent(id))/reject", token: token, body: RejectBookingRequest(reason: reason))
        let wrapper = try await decode(BaseMutationResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to reject booking") }
    }

    static func createCpVisit(
        token: String,
        request: CreateCpVisitRequest,
        idempotencyKey: String? = nil
    ) async throws -> CreateCpVisitResponse {
        let headers = idempotencyKey.map { ["Idempotency-Key": $0] } ?? [:]
        let data = try await post(
            path: "/api/marketing/clientPlaceVisits/create",
            token: token,
            body: request,
            headers: headers
        )
        let wrapper = try await decode(CreateCpVisitResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to create CP visit") }
        return wrapper
    }

    struct OutOfStationHandoffRequest: Encodable {
        let clientName: String
        let mobileNumber: String
        let leadId: String?
        let projectId: String
        let scheduledDate: String
        let scheduledTime: String?
        // Owner of the visit, as on a CP.
        let lmoStaffId: String?
        // Proposed site incharge; the GM can change it before confirming.
        let assignedStaffId: String?
        let visitAddress: String?
        let visitLat: Double?
        let visitLng: Double?
        let googleMapsLink: String?
        let notes: String?
        // SV details the GM's approval puts on the site visit (server requires
        // a named visitor, travel mode, and a cab pickup time).
        let attendees: [SiteVisitAttendeeRequest]?
        let expectedAttendeeCount: Int?
        let travelMode: String?
        let pickupTime: String?
    }

    private struct OutOfStationHandoffResponse: Decodable {
        let success: Bool
        let handoffId: String?
        let error: String?
    }

    /// SV cum CP for a client who is out of station: no CP is created, a
    /// pending handoff goes to the GM to confirm on mobile (same as the
    /// telecaller Fix Site Visit on web).
    static func requestOutOfStationHandoff(token: String, request: OutOfStationHandoffRequest) async throws {
        let data = try await post(path: "/api/marketing/outOfStationHandoffs/request", token: token, body: request)
        let wrapper = try await decode(OutOfStationHandoffResponse.self, from: data)
        guard wrapper.success else {
            throw MarketingAPIError.server(wrapper.error ?? "Failed to send to the GM")
        }
    }

    static func createSiteVisit(token: String, request: CreateSiteVisitRequest) async throws -> CreateSiteVisitResponse {
        let data = try await post(path: "/api/marketing/siteVisits/create", token: token, body: request)
        let wrapper = try await decode(CreateSiteVisitResponse.self, from: data)
        guard wrapper.success else {
            throw MarketingAPIError.server(wrapper.error ?? "Failed to schedule site visit")
        }
        return wrapper
    }

    static func searchReferralClientCandidates(
        token: String,
        query: String,
        limit: Int = 25,
        cursor: String? = nil
    ) async throws -> ReferralClientCandidatesResponse {
        var queryItems = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "limit", value: String(limit))
        ]
        if let cursor, !cursor.isEmpty {
            queryItems.append(URLQueryItem(name: "cursor", value: cursor))
        }
        let data = try await get(
            path: "/api/clients/referral-candidates",
            token: token,
            queryItems: queryItems
        )
        let wrapper = try await decode(ReferralClientCandidatesResponse.self, from: data)
        guard wrapper.success else {
            throw MarketingAPIError.server(wrapper.error ?? "Failed to search clients")
        }
        return wrapper
    }

    static func parseAddress(token: String, raw: String) async throws -> ParsedAddressFields {
        let data = try await post(
            path: "/api/address/parse",
            token: token,
            body: AddressParseRequest(raw: raw)
        )
        let wrapper = try await decode(AddressParseResponse.self, from: data)
        guard wrapper.success else {
            throw MarketingAPIError.server(wrapper.error ?? "Could not split address")
        }
        guard let fields = wrapper.fields else {
            throw MarketingAPIError.server("Address fields missing")
        }
        return fields
    }

    static func markClientMet(token: String, request: MarkClientMetRequest) async throws {
        let data = try await post(path: "/api/marketing/clientPlaceVisits/markClientMet", token: token, body: request)
        let wrapper = try await decode(BaseMutationResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to record client met") }
    }

    static func setCpVisitOutcome(
        token: String,
        request: SetCpVisitOutcomeRequest
    ) async throws -> CpRevisitInfo? {
        let data = try await post(path: "/api/marketing/clientPlaceVisits/setOutcome", token: token, body: request)
        let wrapper = try await decode(BaseMutationResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to set outcome") }
        return wrapper.revisit
    }

    static func rejectCpVisitOutcome(
        token: String,
        request: SetCpVisitOutcomeRequest
    ) async throws -> String? {
        let data = try await post(path: "/api/marketing/clientPlaceVisits/setOutcome", token: token, body: request)
        let wrapper = try await decode(BaseMutationResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to reject visit") }
        // The LMO follow-up task exists only when an SV cum CP rejection
        // completes on the spot; one held for GM approval (beyond the
        // geofence) creates it on approval, and other CPs never get one. The
        // backend refuses the rejection outright if it cannot assign the task,
        // so success is the confirmation. Demanding the id here reported
        // saved rejections as failures. Parity with Mconnect.
        let followUpTaskId = wrapper.followUpTaskId?.trimmingCharacters(in: .whitespacesAndNewlines)
        return followUpTaskId?.isEmpty == false ? followUpTaskId : nil
    }

    /// Idempotently creates/links a referred client discovered during a New
    /// Client CP. The backend derives the referrer from the CP visit id.
    static func recordCpReferral(
        token: String,
        request: RecordCpReferralRequest,
        idempotencyKey: String = UUID().uuidString
    ) async throws {
        let data = try await post(
            path: "/api/marketing/clientPlaceVisits/referral",
            token: token,
            body: request,
            headers: ["Idempotency-Key": idempotencyKey]
        )
        let wrapper = try await decode(BaseMutationResponse.self, from: data)
        guard wrapper.success else {
            throw MarketingAPIError.server(wrapper.error ?? "Failed to save referral")
        }
    }

    /// Cancels a CP visit outright (separate endpoint from setOutcome). Used by
    /// the SV-cum-CP "Cancel" outcome. Mirrors setCpVisitOutcome's request/decode.
    static func cancelCpVisit(token: String, id: String, reason: String?) async throws {
        let data = try await post(
            path: "/api/marketing/clientPlaceVisits/cancel",
            token: token,
            body: CancelCpVisitRequest(id: id, reason: reason)
        )
        let wrapper = try await decode(BaseMutationResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to cancel CP visit") }
    }

    // MARK: - Out-of-geofence CP completion (GM approval)

    /// Stashes the staff's out-of-geofence reason on the visit (shown to the approving GM).
    static func setCpGeofenceRemark(
        token: String,
        id: String,
        remark: String,
        lat: Double? = nil,
        lng: Double? = nil,
        distanceMeters: Double? = nil
    ) async throws {
        let data = try await post(
            path: "/api/marketing/cp-visits/geofence-remark",
            token: token,
            body: CpGeofenceRemarkRequest(
                id: id,
                remark: remark,
                lat: lat,
                lng: lng,
                distanceMeters: distanceMeters
            )
        )
        let wrapper = try await decode(BaseMutationResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to save geofence remark") }
    }

    /// [scope] team | all (same views as the web CP Approval page); nil = widest allowed.
    static func getPendingCpApprovals(token: String, scope: String? = nil) async throws -> [CpApprovalItem] {
        let data = try await get(
            path: "/api/marketing/cp-visits/pending-approvals",
            token: token,
            queryItems: scope.map { [URLQueryItem(name: "scope", value: $0)] } ?? []
        )
        let wrapper = try await decode(CpApprovalsResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to load pending approvals") }
        return wrapper.items ?? []
    }

    static func getCpApprovalRoute(token: String, id: String) async throws -> CpApprovalRouteData {
        let data = try await get(
            path: "/api/marketing/cp-visits/approval-route",
            token: token,
            queryItems: [URLQueryItem(name: "id", value: id)]
        )
        let wrapper = try await decode(CpApprovalRouteResponse.self, from: data)
        guard wrapper.success, let route = wrapper.data else {
            throw MarketingAPIError.server(wrapper.error ?? "Failed to load the travelled route")
        }
        return route
    }

    enum CpStaffTracksFetch: Sendable {
        case loaded([CpStaffTrackDTO])
        case forbidden
        /// The server predates the route (404).
        case notDeployed
        case failed
    }

    /// GET /api/marketing/cp-visits/staff-tracks?id=... — read-only CP trip
    /// map data (each involved staff member's path, distance, live fix).
    /// Reads the status itself so a 403 / 404 can be told apart from a
    /// transient failure; never throws.
    static func getCpStaffTracks(token: String, id: String) async -> CpStaffTracksFetch {
        var components = URLComponents(string: "\(baseURL)/api/marketing/cp-visits/staff-tracks")
        components?.queryItems = [URLQueryItem(name: "id", value: id)]
        guard let url = components?.url else { return .failed }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            let (data, response) = try await IssueReporter.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 403 { return .forbidden }
            if status == 404 { return .notDeployed }
            guard (200..<300).contains(status) else { return .failed }
            let wrapper = try JSONDecoder().decode(CpStaffTracksResponse.self, from: data)
            guard wrapper.success == true, let staff = wrapper.data?.staff else { return .failed }
            return .loaded(staff)
        } catch {
            return .failed
        }
    }

    static func approveCpCompletion(token: String, id: String) async throws {
        let data = try await post(path: "/api/marketing/cp-visits/approve", token: token, body: IdRequest(id: id))
        let wrapper = try await decode(BaseMutationResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to approve completion") }
    }

    static func rejectCpCompletion(token: String, id: String, remark: String) async throws {
        let data = try await post(
            path: "/api/marketing/cp-visits/reject",
            token: token,
            body: CpApprovalRejectRequest(id: id, remark: remark)
        )
        let wrapper = try await decode(BaseMutationResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to reject completion") }
    }

    static func setSiteVisitOutcome(token: String, request: SetSiteVisitOutcomeRequest) async throws {
        var mutationFailure: Error?
        do {
            let data = try await post(path: "/api/marketing/siteVisits/setOutcome", token: token, body: request)
            let wrapper = try await decode(SiteVisitOutcomeReceipt.self, from: data)
            guard wrapper.success else {
                throw MarketingAPIError.server(wrapper.error ?? "Failed to set site visit outcome")
            }
            if wrapper.confirms(request.outcome) { return }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if let apiError = error as? MarketingAPIError,
               case .unauthorized = apiError {
                throw error
            }
            mutationFailure = error
        }

        var confirmationFailure: Error?
        // Legacy/ambiguous replies get one authoritative read, never a poll loop.
        do {
            let detail = try await getCpVisitDetail(token: token, id: request.id)
            if siteVisitOutcomeWasConfirmed(detail: detail, expectedOutcome: request.outcome) {
                return
            }
            confirmationFailure = MarketingAPIError.server(
                "The outcome was received, but the site visit was not finalized. Refresh the visit and try again."
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            confirmationFailure = error
        }
        if let mutationFailure { throw mutationFailure }
        throw confirmationFailure ?? MarketingAPIError.server("Unable to confirm the saved site visit outcome")
    }

    private static func siteVisitOutcomeWasConfirmed(
        detail: CpVisitDetail,
        expectedOutcome: String
    ) -> Bool {
        // A CP-linked SV envelope carries the CP's outcome at the top level.
        // Read only the SV's own outcome when proposedSiteVisit is present.
        let sv = detail.proposedSiteVisit
        let status = normalizeContractValue(sv?.status ?? detail.status)
        let actualOutcome = normalizeContractValue(sv != nil ? sv?.outcome : detail.outcome)
        let expected = normalizeContractValue(expectedOutcome)
        let outcomeMatches = actualOutcome == expected
            || (expected == "follow_up" && actualOutcome == "postponed")
            || (expected == "postponed" && actualOutcome == "follow_up")
        return outcomeMatches && ["completed", "complete", "done", "closed"].contains(status)
    }

    private static func normalizeContractValue(_ value: String?) -> String {
        value?.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_") ?? ""
    }

    static func scanSiteVisitQR(token: String, qrData: String) async throws -> ScannedSiteVisit {
        let data = try await post(
            path: "/api/marketing/siteVisits/scanQr",
            token: token,
            body: SiteVisitQRScanRequest(qrData: qrData)
        )
        let wrapper = try await decode(SiteVisitQRScanResponse.self, from: data)
        guard wrapper.success, let visit = wrapper.visit else {
            throw MarketingAPIError.server(wrapper.error ?? "Unable to validate this SV QR")
        }
        return visit
    }

    /// Best-effort unlock before a manual outcome close. `setOutcome` only accepts a
    /// visit in on_counselling|picked_from_site|dropped, so advance on-site visits first.
    static func markSiteVisitOnCounselling(token: String, id: String) async throws {
        let data = try await post(
            path: "/api/marketing/siteVisits/markOnCounselling",
            token: token,
            body: SiteVisitIDRequest(id: id)
        )
        let wrapper = try await decode(BaseMutationResponse.self, from: data)
        guard wrapper.success else {
            throw MarketingAPIError.server(wrapper.error ?? "Couldn't start counselling")
        }
    }

    static func postponeSiteVisit(token: String, request: PostponeSiteVisitRequest) async throws {
        let data = try await post(
            path: "/api/marketing/siteVisits/postpone",
            token: token,
            body: request
        )
        let wrapper = try await decode(BaseMutationResponse.self, from: data)
        guard wrapper.success else {
            throw MarketingAPIError.server(wrapper.error ?? "Unable to postpone site visit")
        }
    }

    static func cancelSiteVisit(token: String, request: CancelSiteVisitRequest) async throws {
        let data = try await post(
            path: "/api/marketing/siteVisits/cancel",
            token: token,
            body: request
        )
        let wrapper = try await decode(BaseMutationResponse.self, from: data)
        guard wrapper.success else {
            throw MarketingAPIError.server(wrapper.error ?? "Unable to cancel site visit")
        }
    }

    static func markSiteVisitPickedUp(token: String, id: String) async throws {
        try await runSiteVisitLifecycle(path: "/api/marketing/siteVisits/markPickedUp", token: token, id: id)
    }

    static func markSiteVisitClientStarted(token: String, id: String) async throws {
        try await runSiteVisitLifecycle(path: "/api/marketing/siteVisits/markClientStarted", token: token, id: id)
    }

    static func markSiteVisitArrivedSite(token: String, id: String) async throws {
        try await runSiteVisitLifecycle(path: "/api/marketing/siteVisits/markArrivedSite", token: token, id: id)
    }

    static func markSiteVisitPickedFromSite(token: String, id: String) async throws {
        try await runSiteVisitLifecycle(path: "/api/marketing/siteVisits/markPickedFromSite", token: token, id: id)
    }

    static func markSiteVisitDropped(token: String, id: String) async throws {
        try await runSiteVisitLifecycle(path: "/api/marketing/siteVisits/markDropped", token: token, id: id)
    }

    private static func runSiteVisitLifecycle(path: String, token: String, id: String) async throws {
        let data = try await post(path: path, token: token, body: IdRequest(id: id))
        let wrapper = try await decode(BaseMutationResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to update site visit status") }
    }

    static func convertCpVisitToSiteVisit(
        token: String,
        request: ConvertCpVisitToSiteVisitRequest
    ) async throws -> ConvertCpVisitToSiteVisitResponse {
        let data = try await post(path: "/api/marketing/clientPlaceVisits/convertToSiteVisit", token: token, body: request)
        let wrapper = try await decode(ConvertCpVisitToSiteVisitResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to create site visit") }
        return wrapper
    }

    static func convertSiteVisitToBooking(
        token: String,
        request: ConvertSiteVisitToBookingRequest
    ) async throws -> ConvertSiteVisitToBookingResponse {
        let data = try await post(
            path: "/api/marketing/siteVisits/convertToBooking",
            token: token,
            body: request
        )
        let wrapper = try await decode(ConvertSiteVisitToBookingResponse.self, from: data)
        guard wrapper.success else {
            throw MarketingAPIError.server(wrapper.error ?? "Failed to convert site visit to booking")
        }
        return wrapper
    }

    static func getCpVisitDetail(token: String, id: String) async throws -> CpVisitDetail {
        let data = try await get(
            path: "/api/marketing/clientPlaceVisits/get",
            token: token,
            queryItems: [URLQueryItem(name: "id", value: id)]
        )
        let wrapper = try await decode(CpVisitDetailResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to load visit detail") }
        guard let visit = wrapper.visit else { throw MarketingAPIError.server("Visit detail missing") }
        return visit
    }

    static func getJointCpWorkflowSnapshot(token: String, id: String) async throws -> JointCpWorkflowResponse {
        let data = try await get(
            path: "/api/marketing/clientPlaceVisits/joint-workflow",
            token: token,
            queryItems: [URLQueryItem(name: "id", value: id)]
        )
        let wrapper = try await decode(JointCpWorkflowResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to load Joint CP workflow") }
        guard wrapper.workflow != nil else { throw MarketingAPIError.server("Joint CP workflow missing") }
        return wrapper
    }

    static func getJointCpWorkflow(token: String, id: String) async throws -> JointCpWorkflow {
        let snapshot = try await getJointCpWorkflowSnapshot(token: token, id: id)
        guard let workflow = snapshot.workflow else {
            throw MarketingAPIError.server("Joint CP workflow missing")
        }
        return workflow
    }

    static func preflightJointCpArrival(
        token: String,
        request: JointCpLocationRequest
    ) async throws -> JointCpWorkflow {
        let data = try await post(
            path: "/api/marketing/clientPlaceVisits/joint-arrival-preflight",
            token: token,
            body: request
        )
        let wrapper = try await decode(JointCpWorkflowResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Joint CP location check failed") }
        guard let workflow = wrapper.workflow else { throw MarketingAPIError.server("Joint CP workflow missing") }
        return workflow
    }

    static func markJointCpParticipantReady(
        token: String,
        request: JointCpLocationRequest
    ) async throws -> JointCpWorkflow {
        let data = try await post(
            path: "/api/marketing/clientPlaceVisits/joint-participant-ready",
            token: token,
            body: request
        )
        let wrapper = try await decode(JointCpWorkflowResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Joint CP proximity check failed") }
        guard let workflow = wrapper.workflow else { throw MarketingAPIError.server("Joint CP workflow missing") }
        return workflow
    }

    static func submitJointCpReview(
        token: String,
        request: JointCpSubmitReviewRequest,
        idempotencyKey: String
    ) async throws -> JointCpWorkflow {
        let data = try await post(
            path: "/api/marketing/clientPlaceVisits/joint-submit-review",
            token: token,
            body: request,
            headers: ["Idempotency-Key": idempotencyKey]
        )
        let wrapper = try await decode(JointCpWorkflowResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to send outcome for review") }
        guard let workflow = wrapper.workflow else { throw MarketingAPIError.server("Joint CP workflow missing") }
        return workflow
    }

    static func completeJointCpReview(
        token: String,
        request: JointCpCompleteReviewRequest,
        idempotencyKey: String
    ) async throws -> JointCpWorkflow {
        let data = try await post(
            path: "/api/marketing/clientPlaceVisits/joint-complete-review",
            token: token,
            body: request,
            headers: ["Idempotency-Key": idempotencyKey]
        )
        let wrapper = try await decode(JointCpWorkflowResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to complete Joint CP review") }
        guard let workflow = wrapper.workflow else { throw MarketingAPIError.server("Joint CP workflow missing") }
        let expectedCredits = Set([workflow.outcomeOwnerStaffId, workflow.reviewerStaffId].compactMap { $0 })
        if let credits = wrapper.creditedStaffIds ?? workflow.creditedStaffIds,
           !Set(credits).isSuperset(of: expectedCredits) {
            throw MarketingAPIError.server("Joint CP completed without crediting both participants")
        }
        return workflow
    }

    static func getCompletedCpCount(
        token: String,
        date: String,
        staffId: String? = nil
    ) async throws -> CpCompletedCountResponse {
        var queryItems = [URLQueryItem(name: "date", value: date)]
        if let staffId, !staffId.isEmpty {
            queryItems.append(URLQueryItem(name: "staffId", value: staffId))
        }
        let data = try await get(
            path: "/api/marketing/clientPlaceVisits/completed-count",
            token: token,
            queryItems: queryItems
        )
        let wrapper = try await decode(CpCompletedCountResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to load completed CP count") }
        return wrapper
    }

    static func getMyMarketingCpVisits(
        token: String,
        fromDate: String? = nil,
        toDate: String? = nil,
        scope: String = "all",
        limit: Int? = nil,
        search: String? = nil,
        assignedStaffId: String? = nil,
        telecallerStaffId: String? = nil,
        status: String? = nil,
        outcome: String? = nil,
        cpType: String? = nil,
        pageSize: Int? = nil
    ) async throws -> [CpVisitDetail] {
        (try await getMarketingCpVisitPage(
            token: token,
            fromDate: fromDate,
            toDate: toDate,
            scope: scope,
            limit: limit,
            search: search,
            assignedStaffId: assignedStaffId,
            telecallerStaffId: telecallerStaffId,
            status: status,
            outcome: outcome,
            cpType: cpType,
            pageSize: pageSize
        )).visits
    }

    static func getMarketingCpVisitPage(
        token: String,
        fromDate: String? = nil,
        toDate: String? = nil,
        scope: String = "all",
        limit: Int? = nil,
        search: String? = nil,
        assignedStaffId: String? = nil,
        telecallerStaffId: String? = nil,
        status: String? = nil,
        outcome: String? = nil,
        cpType: String? = nil,
        cursor: String? = nil,
        pageSize: Int? = nil
    ) async throws -> MyMarketingCpVisitsResponse {
        var items = [URLQueryItem(name: "scope", value: scope)]
        if let fromDate, !fromDate.isEmpty {
            items.append(URLQueryItem(name: "fromDate", value: fromDate))
        }
        if let toDate, !toDate.isEmpty {
            items.append(URLQueryItem(name: "toDate", value: toDate))
        }
        if let limit {
            items.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        if let search = search?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty {
            items.append(URLQueryItem(name: "search", value: search))
        }
        if let assignedStaffId, !assignedStaffId.isEmpty { items.append(URLQueryItem(name: "assignedStaffId", value: assignedStaffId)) }
        if let telecallerStaffId, !telecallerStaffId.isEmpty { items.append(URLQueryItem(name: "telecallerStaffId", value: telecallerStaffId)) }
        if let status, !status.isEmpty { items.append(URLQueryItem(name: "status", value: status)) }
        if let outcome, !outcome.isEmpty { items.append(URLQueryItem(name: "outcome", value: outcome)) }
        if let cpType, !cpType.isEmpty { items.append(URLQueryItem(name: "cpType", value: cpType)) }
        if let cursor, !cursor.isEmpty { items.append(URLQueryItem(name: "cursor", value: cursor)) }
        if let pageSize { items.append(URLQueryItem(name: "pageSize", value: String(pageSize))) }
        let data = try await get(path: "/api/marketing/clientPlaceVisits/my", token: token, queryItems: items)
        let wrapper = try await decode(MyMarketingCpVisitsResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to load CP visits") }
        return wrapper
    }

    static func getMarketingCpVisitFilterOptions(
        token: String,
        scope: String,
        fromDate: String? = nil,
        toDate: String? = nil
    ) async throws -> CpVisitFilterOptionsResponse {
        var items = [URLQueryItem(name: "scope", value: scope)]
        if let fromDate, !fromDate.isEmpty { items.append(URLQueryItem(name: "fromDate", value: fromDate)) }
        if let toDate, !toDate.isEmpty { items.append(URLQueryItem(name: "toDate", value: toDate)) }
        let data = try await get(
            path: "/api/marketing/clientPlaceVisits/filter-options",
            token: token,
            queryItems: items,
            cachePolicy: .reloadIgnoringLocalCacheData
        )
        let wrapper = try await decode(CpVisitFilterOptionsResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? "Failed to load CP filters") }
        return wrapper
    }

    // MARK: - HTTP

    private static func get(
        path: String,
        token: String,
        queryItems: [URLQueryItem] = [],
        cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy
    ) async throws -> Data {
        var components = URLComponents(string: "\(baseURL)\(path)")
        if !queryItems.isEmpty { components?.queryItems = queryItems }
        guard let url = components?.url else { throw MarketingAPIError.badURL }
        var request = URLRequest(url: url, cachePolicy: cachePolicy)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return try await perform(request)
    }

    private static func post<T: Encodable>(
        path: String,
        token: String,
        body: T,
        headers: [String: String] = [:]
    ) async throws -> Data {
        guard let url = URL(string: "\(baseURL)\(path)") else { throw MarketingAPIError.badURL }
        var request = URLRequest(url: url)
        if slowMutationPaths.contains(path) {
            request.timeoutInterval = 90
        }
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.httpBody = try JSONEncoder().encode(body)
        return try await perform(request)
    }

    private static func patch<T: Encodable>(path: String, token: String, body: T) async throws -> Data {
        guard let url = URL(string: "\(baseURL)\(path)") else { throw MarketingAPIError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return try await perform(request)
    }

    private static func pathComponent(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? value
    }

    private static func perform(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await IssueReporter.data(for: request)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 {
                SessionInvalidationBus.emit(for: request, responseData: data)
                throw MarketingAPIError.unauthorized
            }
            if [429, 502, 503, 504].contains(http.statusCode) {
                let retryAfter = (http.value(forHTTPHeaderField: "Retry-After"))
                    .flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                throw MarketingAPIError.serverBusy(retryAfterSeconds: retryAfter)
            }
            if http.statusCode >= 400 {
                if http.statusCode == 409,
                   let duplicate = try? JSONDecoder().decode(NewClientDuplicateResponse.self, from: data),
                   duplicate.code == "NEW_CLIENT_ALREADY_EXISTS",
                   let client = duplicate.client {
                    throw MarketingAPIError.newClientAlreadyExists(
                        client,
                        duplicate.error ?? "This number already exists as a client. Convert to another type of CP."
                    )
                }
                if http.statusCode == 400,
                   let sameDay = try? JSONDecoder().decode(SameDayCpVisitResponse.self, from: data),
                   sameDay.code == "DUPLICATE_CP_VISIT",
                   let existing = sameDay.existingVisit,
                   !existing.visitId.isEmpty {
                    throw MarketingAPIError.sameDayCpVisitExists(
                        visitId: existing.visitId,
                        ownerStaffId: existing.ownerStaffId,
                        ownerName: existing.ownerName,
                        message: sameDay.error
                            ?? "This client already has a CP visit on this day. Only one CP visit per client is allowed per day."
                    )
                }
                if let normalized = try? JSONDecoder().decode(NormalizedAPIErrorResponse.self, from: data),
                   normalized.code != nil || normalized.error != nil {
                    throw MarketingAPIError.structuredServer(
                        code: normalized.code,
                        message: friendlyStructuredServerMessage(normalized),
                        fieldErrors: normalized.fieldErrors,
                        correlationId: normalized.correlationId
                    )
                }
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let error = json["error"] as? String {
                    throw MarketingAPIError.server(friendlyServerMessage(error))
                }
                throw MarketingAPIError.server("Request failed (\(http.statusCode))")
            }
        }
        return data
    }

    private static func friendlyServerMessage(_ raw: String) -> String {
        let markers = ["Uncaught Error:", "Uncaught ConvexError:"]
        let actionable = markers.compactMap { marker -> String? in
            guard let range = raw.range(of: marker, options: .caseInsensitive) else { return nil }
            return String(raw[range.upperBound...])
        }.first ?? raw
        let message = actionable.components(separatedBy: .newlines)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if message.localizedCaseInsensitiveContains("TEMPLATE_REQUIRED")
            || message.localizedCaseInsensitiveContains("template is missing") {
            return "Joint CP template is missing for one of these staff. Ask admin to update the IAM template."
        }
        if message.localizedCaseInsensitiveContains("SAME_TEMPLATE_NOT_ALLOWED")
            || (message.localizedCaseInsensitiveContains("same template")
                && !message.localizedCaseInsensitiveContains("same template level")) {
            return "Both staff use the same IAM template. Select staff from different template levels."
        }
        if message.localizedCaseInsensitiveContains("TEMPLATE_LEVEL_REQUIRED")
            || message.localizedCaseInsensitiveContains("designation level is missing") {
            return "Joint CP template level is missing. Ask admin to configure a numeric level for both staff members' effective IAM templates."
        }
        if message.localizedCaseInsensitiveContains("SAME_TEMPLATE_LEVEL_NOT_ALLOWED")
            || message.localizedCaseInsensitiveContains("different designation levels") {
            return "Both staff have the same Joint CP template level. Select staff with different template levels."
        }
        if message.localizedCaseInsensitiveContains("INVALID_JOINT_CP_ROLE_PAIR") {
            return "The selected IAM templates do not form a valid Joint CP role pair. Ask admin to check the templates."
        }
        return message.isEmpty ? "Request failed" : message
    }

    private static func friendlyStructuredServerMessage(
        _ response: NormalizedAPIErrorResponse
    ) -> String {
        switch response.code?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "PARTNER_LOCATION_STALE", "LOCATION_ACCURACY_LOW", "PARTNER_TOO_FAR":
            return "The server still has an outdated Joint CP location restriction. Please contact admin."
        case "TEMPLATE_REQUIRED":
            return "Joint CP template is missing for one of these staff. Ask admin to update the IAM template."
        case "SAME_TEMPLATE_NOT_ALLOWED":
            return "Both staff use the same IAM template. Select staff from different template levels."
        case "TEMPLATE_LEVEL_REQUIRED":
            return "Joint CP template level is missing. Ask admin to configure a numeric level for both staff members' effective IAM templates."
        case "SAME_TEMPLATE_LEVEL_NOT_ALLOWED":
            return "Both staff have the same Joint CP template level. Select staff with different template levels."
        case "INVALID_JOINT_CP_ROLE_PAIR":
            return "The selected IAM templates do not form a valid Joint CP role pair. Ask admin to check the templates."
        default:
            return friendlyServerMessage(response.error ?? "Request failed")
        }
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) async throws -> T {
        do {
            return try await BackgroundJSONDecoder.decode(type, from: data)
        } catch {
            throw MarketingAPIError.decoding(error)
        }
    }
}

/// One out-of-geofence CP completion awaiting GM approval. Mirrors Android
/// `GeoTrackApi.CpApprovalItem`. Powers the GM approval queue (UI is a later slice).
struct CpApprovalItem: Codable, Identifiable, Sendable {
    let id: String
    /// Why it waits: "out_of_geofence", or "client_not_met_sv" (client not met
    /// on a Same Area SV's CP: the GM confirms the SV or sends the CP back).
    /// Older servers send none.
    let reason: String?
    let svScheduledDate: String?
    let svScheduledTime: String?
    let outcome: String?
    let notes: String?
    let cpType: String?
    let clientName: String?
    let staffName: String?
    let staffId: String?
    let placeName: String?
    let placeAddress: String?
    let distanceMeters: Double?
    let travelledDistanceMeters: Double?
    let completionLat: Double?
    let completionLng: Double?
    let staffRemark: String?
    let photoUrl: String?
    let requestedAt: Double?
    let scheduledDate: String?
    let scheduledTime: String?
    let startedAt: Double?
    let completedAt: Double?
    let arrivalVerifiedAt: Double?
    let startLat: Double?
    let startLng: Double?
    let endLat: Double?
    let endLng: Double?
    let arrivalLat: Double?
    let arrivalLng: Double?
    let placeLat: Double?
    let placeLng: Double?
    // The GM this completion waits on; only they can approve/reject. Older
    // backends omit these (canDecide nil = unknown, buttons shown).
    var gmStaffId: String? = nil
    var gmName: String? = nil
    var canDecide: Bool? = nil
}

private struct CpApprovalRouteResponse: Decodable {
    let success: Bool
    let error: String?
    let data: CpApprovalRouteData?
}

struct CpApprovalRouteData: Decodable, Sendable {
    let id: String
    /// Whose GPS to read from the geo service when Convex has no points.
    let staffId: String?
    let startedAt: Double?
    let endedAt: Double?
    let startLat: Double?
    let startLng: Double?
    let endLat: Double?
    let endLng: Double?
    let routePoints: [CpApprovalRoutePoint]
    let routeSource: String?

    private enum CodingKeys: String, CodingKey {
        case id, staffId, startedAt, endedAt, startLat, startLng, endLat, endLng, routePoints, routeSource
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        staffId = try container.decodeIfPresent(String.self, forKey: .staffId)
        startedAt = try container.decodeIfPresent(Double.self, forKey: .startedAt)
        endedAt = try container.decodeIfPresent(Double.self, forKey: .endedAt)
        startLat = try container.decodeIfPresent(Double.self, forKey: .startLat)
        startLng = try container.decodeIfPresent(Double.self, forKey: .startLng)
        endLat = try container.decodeIfPresent(Double.self, forKey: .endLat)
        endLng = try container.decodeIfPresent(Double.self, forKey: .endLng)
        routePoints = try container.decodeIfPresent([CpApprovalRoutePoint].self, forKey: .routePoints) ?? []
        routeSource = try container.decodeIfPresent(String.self, forKey: .routeSource)
    }
}

struct CpApprovalRoutePoint: Decodable, Sendable {
    let lat: Double
    let lng: Double
    let recordedAt: Double
}

/// 400 reply for a second same-day CP visit for one client (DUPLICATE_CP_VISIT).
private struct SameDayCpVisitResponse: Decodable {
    struct Existing: Decodable {
        let visitId: String
        let ownerStaffId: String?
        let ownerName: String?
    }
    let code: String?
    let error: String?
    let existingVisit: Existing?
}

/// The booking visit/source lookup could not answer (5xx, network failure or
/// an unreadable reply). Not a "no source" answer: Send for approval waits.
struct BookingVisitSourceLookupFailure: LocalizedError {
    var errorDescription: String? { "Visit/source lookup failed." }
}

enum MarketingAPIError: LocalizedError {
    case badURL
    case unauthorized
    case newClientAlreadyExists(BookingClientProfile, String)
    /// One CP visit per client per day: the visit that already holds the day
    /// and whose it is (server code DUPLICATE_CP_VISIT).
    case sameDayCpVisitExists(visitId: String, ownerStaffId: String?, ownerName: String?, message: String)
    case structuredServer(code: String?, message: String, fieldErrors: [String: String]?, correlationId: String?)
    case server(String)
    case decoding(Error)
    /// The MMS server is full for everyone (429 "TooManyConcurrentRequests",
    /// 502/503/504): the same request works a little later.
    case serverBusy(retryAfterSeconds: Double?)

    var errorDescription: String? {
        switch self {
        case .badURL: return "Invalid URL"
        case .unauthorized: return "Session expired. Please sign in again."
        case .newClientAlreadyExists(_, let message): return message
        case .sameDayCpVisitExists(_, _, _, let message): return message
        case .structuredServer(_, let message, let fieldErrors, let correlationId):
            if !message.isEmpty && message != "Request failed" { return message }
            if let fieldMessage = fieldErrors?.values.first, !fieldMessage.isEmpty { return fieldMessage }
            if let correlationId, !correlationId.isEmpty { return "Request failed. Reference: \(correlationId)" }
            return "Request failed"
        case .server(let message): return message
        case .decoding(let error): return "Failed to decode response: \(error.localizedDescription)"
        case .serverBusy: return "The server is busy right now. Please try again shortly."
        }
    }
}

// MARK: - SV & CP update flow (MMS-278 / MMS-279, Android parity)

/// QR scan → On Site (In Time), with the phone's GPS when it has one.
struct SiteVisitOnSiteRequest: Encodable, Sendable {
    let id: String
    let lat: Double?
    let lng: Double?
    let accuracyM: Double?
}

struct SiteVisitSessionAudioRequest: Encodable, Sendable {
    let id: String
    let storageId: String
    let durationMs: Int64?
}

struct CpMeetingAudioRequest: Encodable, Sendable {
    /// The CP trip (fieldVisits) id or the CP visit id.
    let visitId: String
    let storageId: String
    let durationMs: Int64?
    let arrivalPhotoStorageId: String?
}

struct SiteVisitOutcomeAnswersRequest: Encodable, Sendable {
    let id: String
    /// converted_to_booking | follow_up
    let outcome: String
    /// MMS-278 outcome questions (keys as in SvOutcomeAnswersRules).
    let outcomeAnswers: SvOutcomeAnswersFields
}

/// Airix live session for the counselling recording / the Not Booking "Record".
struct SvLiveSessionResponse: Decodable, Sendable {
    let success: Bool?
    let enabled: Bool?
    let sessionId: String?
    let wsUrl: String?
    let error: String?
}

struct SvAiSuggestion: Decodable, Equatable, Sendable {
    let suggestedOutcome: String?
    let confidence: String?
    let summary: String?
    let incomeRange: String?
    let budgetPreferred: String?
    let repaymentMode: String?
    let propertyType: String?
    let bookingReasons: [String]?
    let followUpReasons: [String]?
}

struct SvAiSuggestionResponse: Decodable, Sendable {
    let success: Bool?
    let enabled: Bool?
    /// disabled | waiting_for_audio | queued | submitted | completed | failed
    let status: String?
    let error: String?
    let suggestion: SvAiSuggestion?
}

struct CpAiSuggestion: Decodable, Equatable, Sendable {
    let suggestedOutcome: String?
    let outcomeLabel: String?
    let confidence: String?
    let summary: String?
}

struct CpAiSuggestionResponse: Decodable, Sendable {
    let success: Bool?
    let enabled: Bool?
    let status: String?
    let error: String?
    let suggestion: CpAiSuggestion?
}

private struct SvFlowMutationResponse: Decodable {
    let success: Bool
    let error: String?
}

extension MarketingConvexAPIService {
    /// QR scan → On Site with GPS (location optional; older servers ignore it).
    static func markSiteVisitOnSite(
        token: String,
        id: String,
        lat: Double?,
        lng: Double?,
        accuracyM: Double?
    ) async throws {
        let data = try await post(
            path: "/api/marketing/siteVisits/markOnCounselling",
            token: token,
            body: SiteVisitOnSiteRequest(id: id, lat: lat, lng: lng, accuracyM: accuracyM)
        )
        try await requireSuccess(data, fallback: "Couldn't mark the client On Site")
    }

    /// Site Incharge's "Start Counselling" after the QR scan (status unchanged).
    static func startSiteVisitCounselling(token: String, id: String) async throws {
        let data = try await post(
            path: "/api/marketing/siteVisits/startCounselling",
            token: token,
            body: SiteVisitIDRequest(id: id)
        )
        try await requireSuccess(data, fallback: "Couldn't save the counselling start")
    }

    /// The counselling recording stopped (the Outcome tap); the outcome opens after it.
    static func stopSiteVisitCounselling(token: String, id: String) async throws {
        let data = try await post(
            path: "/api/marketing/siteVisits/stopCounselling",
            token: token,
            body: SiteVisitIDRequest(id: id)
        )
        try await requireSuccess(data, fallback: "Couldn't save the counselling stop")
    }

    /// Site Incharge assigns the follow-up CP of a Not Booking SV (Android
    /// AssignFollowUpCpBottomSheet → POST siteVisits/assignFollowUpCp).
    static func assignSiteVisitFollowUpCp(
        token: String,
        id: String,
        assignedStaffId: String,
        scheduledDate: String,
        scheduledTime: String?,
        notes: String?,
        visitAddress: String?
    ) async throws {
        let data = try await post(
            path: "/api/marketing/siteVisits/assignFollowUpCp",
            token: token,
            body: AssignFollowUpCpRequest(
                id: id,
                assignedStaffId: assignedStaffId,
                scheduledDate: scheduledDate,
                scheduledTime: scheduledTime,
                notes: notes,
                visitAddress: visitAddress
            )
        )
        try await requireSuccess(data, fallback: "Could not assign the CP. Try again.")
    }

    /// Airix live session for the counselling recording; nil = record without live text.
    static func createSiteVisitLiveSession(token: String, id: String) async throws -> URL? {
        let data = try await post(
            path: "/api/marketing/siteVisits/liveSession",
            token: token,
            body: SiteVisitIDRequest(id: id)
        )
        return try await liveSessionURL(from: data)
    }

    /// Airix session for the Not Booking remarks "Record"; nil = not available.
    static func createSiteVisitDictationSession(token: String, id: String) async throws -> URL? {
        let data = try await post(
            path: "/api/marketing/siteVisits/dictationSession",
            token: token,
            body: SiteVisitIDRequest(id: id)
        )
        return try await liveSessionURL(from: data)
    }

    static func getSiteVisitAiSuggestion(token: String, id: String) async throws -> SvAiSuggestionResponse {
        let data = try await get(
            path: "/api/marketing/siteVisits/aiSuggestion",
            token: token,
            queryItems: [URLQueryItem(name: "id", value: id)],
            cachePolicy: .reloadIgnoringLocalCacheData
        )
        return try await decode(SvAiSuggestionResponse.self, from: data)
    }

    static func getCpAiSuggestion(token: String, id: String) async throws -> CpAiSuggestionResponse {
        let data = try await get(
            path: "/api/marketing/clientPlaceVisits/aiSuggestion",
            token: token,
            queryItems: [URLQueryItem(name: "id", value: id)],
            cachePolicy: .reloadIgnoringLocalCacheData
        )
        return try await decode(CpAiSuggestionResponse.self, from: data)
    }

    /// Booking path: the outcome questions, saved before the booking form.
    static func saveSiteVisitOutcomeAnswers(token: String, request: SiteVisitOutcomeAnswersRequest) async throws {
        let data = try await post(path: "/api/marketing/siteVisits/outcomeAnswers", token: token, body: request)
        try await requireSuccess(data, fallback: "Couldn't save the outcome questions")
    }

    static func saveSiteVisitSessionAudio(token: String, request: SiteVisitSessionAudioRequest) async throws {
        let data = try await post(path: "/api/marketing/siteVisits/sessionAudio", token: token, body: request)
        try await requireSuccess(data, fallback: "Couldn't save the counselling recording")
    }

    static func saveCpMeetingAudio(token: String, request: CpMeetingAudioRequest) async throws {
        let data = try await post(path: "/api/geotrack/visit/meeting-audio", token: token, body: request)
        try await requireSuccess(data, fallback: "Couldn't save the meeting recording")
    }

    /// Whether the server has the SV & CP update flow (MMS-278/279): asks the AI
    /// suggestion route with no id. The new server answers 400 "id is required"
    /// (no work done); an older one has no such route (plain 404). Nil when the
    /// network failed (unknown).
    static func probeSvFlowSupport(token: String) async -> Bool? {
        do {
            _ = try await get(
                path: "/api/marketing/siteVisits/aiSuggestion",
                token: token,
                cachePolicy: .reloadIgnoringLocalCacheData
            )
            return true
        } catch where isRouteMissing(error) {
            return false
        } catch MarketingAPIError.server, MarketingAPIError.structuredServer {
            return true
        } catch {
            return nil
        }
    }

    /// The server doesn't have this route yet (Convex answers a plain 404 "No
    /// matching routes found"): an older server without the MMS-278/279 flow.
    /// Callers fall back to the app's earlier behaviour instead of failing.
    static func isRouteMissing(_ error: Error) -> Bool {
        if case MarketingAPIError.server(let message) = error { return message == "Request failed (404)" }
        return false
    }

    private static func requireSuccess(_ data: Data, fallback: String) async throws {
        let wrapper = try await decode(SvFlowMutationResponse.self, from: data)
        guard wrapper.success else { throw MarketingAPIError.server(wrapper.error ?? fallback) }
    }

    private static func liveSessionURL(from data: Data) async throws -> URL? {
        let wrapper = try await decode(SvLiveSessionResponse.self, from: data)
        guard wrapper.success == true, wrapper.enabled == true,
              let raw = wrapper.wsUrl, raw.hasPrefix("ws") else { return nil }
        return URL(string: raw)
    }
}

extension CpApprovalItem {
    /// Client not met on a Same Area SV's CP: approve = Confirm SV, reject = Send back.
    var isClientNotMetSv: Bool { reason == "client_not_met_sv" }
}
