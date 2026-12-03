//
//  PowerwallViewModel.swift
//  Powerwall-TV
//
//  Created by Simon Loffler on 17/3/2025.
//


import Foundation
import Combine
import AuthenticationServices
#if canImport(WidgetKit) && !os(tvOS)
import WidgetKit
#endif
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

enum LoginMode: String, CaseIterable {
    case local = "local"
    case fleetAPI = "fleetAPI"
}

let sceneScaleRange: ClosedRange<Double> = 0.80...1.20
let sceneScaleStep: Double = 0.05
let sceneHorizontalOffsetRange: ClosedRange<Double> = -0.20...0.20
let sceneHorizontalOffsetStep: Double = 0.02
let sceneVerticalOffsetRange: ClosedRange<Double> = -0.20...0.20
let sceneVerticalOffsetStep: Double = 0.02

func clampSceneScale(_ value: Double) -> Double {
    min(max(value, sceneScaleRange.lowerBound), sceneScaleRange.upperBound)
}

func clampSceneHorizontalOffset(_ value: Double) -> Double {
    min(max(value, sceneHorizontalOffsetRange.lowerBound), sceneHorizontalOffsetRange.upperBound)
}

func clampSceneVerticalOffset(_ value: Double) -> Double {
    min(max(value, sceneVerticalOffsetRange.lowerBound), sceneVerticalOffsetRange.upperBound)
}

class PowerwallViewModel: ObservableObject {
    // Published properties for UI binding

    var isDemoMode: Bool { ipAddress.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "demo" }

    /// Which `DemoHouseTour` sky demo mode is showing. Not saved.
    @Published var demoSceneIndex: Int = 0
    /// Which demo car and paint is parked. Advances faster than the sky. Not saved.
    @Published var demoColourIndex: Int = 0

    // Local login
    @Published var loginMode: LoginMode = LoginMode(rawValue: UserDefaults.standard.string(forKey: "loginMode") ?? LoginMode.fleetAPI.rawValue) ?? .fleetAPI
    @Published var ipAddress: String = UserDefaults.standard.string(forKey: "gatewayIP") ?? "" {
        didSet {
            if isDemoMode {
                errorMessage = nil
                infoMessage = nil
            }
        }
    }
    @Published var wallConnectorIPAddress: String = UserDefaults.standard.string(forKey: "wallConnectorIP") ?? ""
    @Published var username: String = UserDefaults.standard.string(forKey: "username") ?? "customer"
    @Published var password: String = KeychainWrapper.standard.string(forKey: "gatewayPassword") ?? ""
    @Published var preventScreenSaver: Bool = UserDefaults.standard.bool(forKey: "preventScreenSaver")
    @Published var showLessPrecision: Bool = UserDefaults.standard.bool(forKey: "showLessPrecision") {
        didSet {
            UserDefaults.standard.set(showLessPrecision, forKey: "showLessPrecision")
            publishEnergyWidget()
        }
    }
    @Published var alwaysShowPowerwallRuntimeEstimate: Bool = UserDefaults.standard.bool(forKey: "alwaysShowPowerwallRuntimeEstimate")
    @Published var showVehicles: Bool = UserDefaults.standard.object(forKey: "showVehicles") as? Bool ?? false
    @Published var showSchedulerButton: Bool = UserDefaults.standard.object(forKey: "showSchedulerButton") as? Bool ?? false
    @Published var showInMenuBar: Bool = UserDefaults.standard.bool(forKey: "showInMenuBar")
    @Published var keepWindowInFront: Bool = UserDefaults.standard.bool(forKey: "keepWindowInFront")
    @Published var autoHideSummaryOnOverlap: Bool = UserDefaults.standard.object(forKey: "autoHideSummaryOnOverlap") as? Bool ?? false
    @Published var autoHideButtonsOnOverlap: Bool = UserDefaults.standard.object(forKey: "autoHideButtonsOnOverlap") as? Bool ?? false
    /// macOS Display checkbox. A visible window whose app is not active stops
    /// animations and draws chevrons along each power flow. Off screen always stops.
    /// Missing preference stays off, so a visible unfocused window keeps animating.
    @Published var pauseAnimationWhenUnfocused: Bool = PauseAnimationWhenUnfocused.stored() {
        didSet {
            UserDefaults.standard.set(pauseAnimationWhenUnfocused, forKey: PauseAnimationWhenUnfocused.key)
        }
    }
    /// Off-screen pauses playback. Visible but unfocused pauses only when
    /// `pauseAnimationWhenUnfocused` is on. Not saved.
    @Published var appAttention: AppAttention = .focused
    /// When the app last entered the background. The graph uses this to animate fresh figures.
    var lastEnteredBackground: Date?
    private var sceneAttention: AppAttention = .focused
    private var windowAttention: AppAttention?

    func noteSceneAttention(_ attention: AppAttention) {
        sceneAttention = attention
        refreshAppAttention()
    }

    func noteWindowAttention(_ attention: AppAttention) {
        windowAttention = attention
        refreshAppAttention()
    }

    private func refreshAppAttention() {
        #if os(macOS)
        // A hidden or backgrounded app stays paused even if a window report is still visible.
        let next = sceneAttention == .hidden ? AppAttention.hidden : (windowAttention ?? sceneAttention)
        #else
        let next = sceneAttention
        #endif
        if appAttention != next {
            appAttention = next
        }
    }
    @Published var sceneScale: Double = clampSceneScale(UserDefaults.standard.object(forKey: "sceneScale") as? Double ?? 1.0)
    @Published var sceneHorizontalOffset: Double = clampSceneHorizontalOffset(UserDefaults.standard.object(forKey: "sceneHorizontalOffset") as? Double ?? 0.0)
    @Published var sceneVerticalOffset: Double = clampSceneVerticalOffset(UserDefaults.standard.object(forKey: "sceneVerticalOffset") as? Double ?? 0.0)
    @Published var showHouseScene: Bool = UserDefaults.standard.object(forKey: HouseScenePose.Key.show) as? Bool ?? true {
        didSet { UserDefaults.standard.set(showHouseScene, forKey: HouseScenePose.Key.show) }
    }
    @Published var houseScenePose: HouseScenePose = .stored() {
        didSet {
            let clamped = houseScenePose.clamped()
            if clamped != houseScenePose {
                houseScenePose = clamped
                return
            }
            if clamped != oldValue {
                clamped.write()
            }
        }
    }
    @Published var currentEnergySiteIndex: Int = UserDefaults.standard.integer(forKey: "currentEnergySiteIndex")
    @Published var lastChargingWallConnectorVIN: String = UserDefaults.standard.string(forKey: "lastChargingWallConnectorVIN") ?? ""
    @Published var energySites: [Product] = []
    @Published var electricityMapsZone: String = UserDefaults.standard.string(forKey: "electricityMaps_zone") ?? ""
    @Published var gridCarbonIntensity: Int?
    @Published var gridFossilFuelPercentage: Double?

    @Published var data: PowerwallData? {
        didSet { publishEnergyWidget() }
    }
    @Published var batteryPercentage: BatteryPercentage? {
        didSet { publishEnergyWidget() }
    }
    @Published var gridStatus: GridStatus?
    /// Fleet API `live_status.island_status` (e.g. on_grid, off_grid_intentional, off_grid_unintentional).
    @Published var islandStatus: String?
    /// Fleet API `live_status.storm_mode_active` — Storm Watch is currently active.
    @Published var stormModeActive: Bool = false
    @Published var errorMessage: String?
    @Published var infoMessage: String?
    @Published var fleetCommandPermissionWarning: String?

    // Tesla Fleet API credentials (replace with your actual values)
    private let clientID = Secrets.clientID
    private let clientSecret = Secrets.clientSecret
    private let redirectURI = "powerwalltv://app/callback"
    private let scopes = "openid energy_device_data vehicle_device_data energy_cmds offline_access"
    private var wiggleWatts = 10.0
    private let runtimeEstimateAverageWindow: TimeInterval = 5 * 60
    private var runtimeEstimateBatteryPowerSamples: [BatteryPowerSample] = []

    // Fleet API-specific properties
    @Published var accessToken: String = KeychainWrapper.standard.string(forKey: "fleetAPI_accessToken") ?? ""
    @Published var energySiteId: String?
    @Published var siteName: String?
    private var energySiteNameCache: [String: String] = UserDefaults.standard.dictionary(forKey: "fleetEnergySiteNames") as? [String: String] ?? [:]
    @Published var batteryPowerHistory: [HistoricalDataPoint] = []
    @Published var batteryPercentageHistory: [HistoricalDataPoint] = []
    @Published var solarPowerHistory: [HistoricalDataPoint] = []
    @Published var homePowerHistory: [HistoricalDataPoint] = []
    @Published var gridPowerHistory: [HistoricalDataPoint] = []
    @Published var currentEndDate: Date = Date()
    @Published var solarEnergyTodayWh: Double?
    @Published var batteryCount: Double?
    @Published var backupReservePercent: Double?
    @Published var version: String?
    @Published var installationDate: Date?
    @Published var vehicles: [FleetVehicle] = []
    @Published var vehicleChargeStates: [String: VehicleChargeSnapshot] = [:]
    @Published var vehicleAppearances: [String: VehicleAppearance] = PowerwallViewModel.loadVehicleAppearances()
    @Published var garageSolar: GarageSolar = .panels
    private var fleetRegionResolved: Bool = false
    @Published var fleetBaseURL: String = UserDefaults.standard.string(forKey: "fleetBaseURL") ?? "https://fleet-api.prd.na.vn.cloud.tesla.com"
    @Published var electricityMapsAPIKey: String = KeychainWrapper.standard.string(forKey: "electricityMaps_apiKey") ?? ""
    private let vehicleListRefreshInterval: TimeInterval = 15 * 60
    private let vehicleChargingRefreshInterval: TimeInterval = 3 * 60
    private let pluggedVehicleCacheInterval: TimeInterval = 60 * 60
    private let listedVehicleRefreshInterval: TimeInterval = 60 * 60
    private let vehicleDataRetryInterval: TimeInterval = 5 * 60
    private let listedVehicleRequestSpacing: TimeInterval = 2
    private var lastVehicleListFetchAt: Date?
    private var lastVehicleDataFetchAt: [String: Date] = [:]
    private var lastVehicleDataAttemptAt: [String: Date] = [:]
    private var isFetchingVehicleList = false
    /// Last garage-tap `/api/1/products` answer. Memory only, so a relaunch checks again.
    private var connectedVehiclesCheckedAt: Date?
    /// Garage taps waiting on the one products request in flight.
    private var connectedVehicleWaiters: [() -> Void] = []
    let paintPolicy = VehiclePaintFetchPolicy()
    private var paintFetchesInFlight = Set<String>()
    /// Memory only: a relaunch may ask an unknown car once more.
    private var paintFetchBlockedUntil: [String: Date] = [:]
    private var vehicleDataFetchesInFlight = Set<String>()
    private var vehicleDataHandledForCurrentConnection = Set<String>()
    private var vehicleDataForbiddenForCurrentConnection = Set<String>()
    private var vehicleChargeCacheGeneration: UInt = 0
    private var hasShownVehicleScopeWarning = false
    private static let vehicleChargeCacheKey = "fleetVehicleChargeCache"
    private static let vehicleAppearanceCacheKey = "fleetVehicleAppearanceCache"
    /// Showroom panel data from `vehicle_data_cached`, keyed by VIN. Only fetched while the showroom is open.
    @Published var vehicleInfo: [String: VehicleInfo] = [:]
    private var vehicleInfoCache: [String: CachedVehicleInfo] = [:]
    private var vehicleInfoFetchesInFlight = Set<String>()
    let vehicleInfoPolicy = VehicleInfoRefreshPolicy()
    private static let vehicleInfoCacheKey = "fleetVehicleInfoCache"

    var garagePresentation: GaragePresentation {
        GaragePresentation.make(
            data: data,
            fallbackVIN: lastChargingWallConnectorVIN,
            appearances: vehicleAppearances,
            solar: garageSolar
        )
    }

    /// Saves the car's paint per VIN (`fleetVehicleAppearanceCache`). A field the new copy lacks keeps
    /// the stored value, so a reply without `car_type` does not forget it.
    func rememberVehicleAppearance(_ appearance: VehicleAppearance, for vin: String) {
        guard appearance.hasUsefulData else { return }
        var updated = vehicleAppearances
        let merged = updated[vin].map { $0.merging(appearance) } ?? appearance
        guard updated[vin] != merged else { return }
        updated[vin] = merged
        vehicleAppearances = updated
        if let data = try? JSONEncoder().encode(updated) {
            UserDefaults.standard.set(data, forKey: Self.vehicleAppearanceCacheKey)
        }
    }

    /// The saved appearance for this VIN, matched without case.
    func storedAppearance(for vin: String) -> VehicleAppearance? {
        vehicleAppearances[vin] ?? vehicleAppearances.first { $0.key.caseInsensitiveCompare(vin) == .orderedSame }?.value
    }

    func clearVehicleAppearanceCache() {
        vehicleAppearances = [:]
        UserDefaults.standard.removeObject(forKey: Self.vehicleAppearanceCacheKey)
    }

    private static func loadVehicleAppearances() -> [String: VehicleAppearance] {
        guard let data = UserDefaults.standard.data(forKey: vehicleAppearanceCacheKey),
              let decoded = try? JSONDecoder().decode([String: VehicleAppearance].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func redactedVIN(_ vin: String) -> String {
        let suffix = vin.suffix(6)
        return "...\(suffix)"
    }

    private func vehicleResponsePreview(from data: Data?) -> String {
        guard let data = data, !data.isEmpty else { return "<empty>" }

        let text = String(data: data, encoding: .utf8) ?? data.map { String(format: "%02x", $0) }.joined()
        let maxLength = 1200
        if text.count > maxLength {
            return "\(text.prefix(maxLength))...<truncated>"
        }

        return text
    }

    private func logVehicleDebug(_ message: String) {
        #if DEBUG
        print("Vehicle API: \(message)")
        #endif
    }

    private func vehicleDataResponseIsAsleepOrOffline(statusCode: Int, data: Data) -> Bool {
        guard statusCode == 408,
              let response = try? JSONDecoder().decode(TeslaAPIErrorResponse.self, from: data) else {
            return false
        }

        return response.error.localizedCaseInsensitiveContains("offline")
            || response.error.localizedCaseInsensitiveContains("asleep")
            || response.error.localizedCaseInsensitiveContains("unavailable")
    }

    private let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private var cancellables = Set<AnyCancellable>()
    private var hasAttemptedAutomaticFleetLogin = false
    private var isPresentingFleetLogin = false
    private var activeAuthSession: ASWebAuthenticationSession?
#if os(macOS) || os(iOS)
    private let authPresentationContextProvider = AuthPresentationContextProvider()
#endif
    private static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    // URLSession instances
    private var localURLSession: URLSession  // For local, insecure connections
    private var fleetURLSession: URLSession = {  // For Fleet API
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 9 // seconds (e.g., request-level timeout)
        config.timeoutIntervalForResource = 9 // seconds (e.g., download task timeout)
        return URLSession(configuration: config)
    }()

    init() {
        // Launch arguments force the same properties the Display toggles set, without
        // writing preferences.
        if CommandLine.arguments.contains("--flat-home") {
            showHouseScene = false
        } else if CommandLine.arguments.contains("--house") {
            showHouseScene = true
        }

        let delegate = InsecureURLSessionDelegate() // Custom delegate for local SSL bypass
        self.localURLSession = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)

        if !Self.isRunningTests,
           let cacheData = UserDefaults.standard.data(forKey: Self.vehicleChargeCacheKey),
           let cache = try? JSONDecoder().decode([String: CachedVehicleChargeSnapshot].self, from: cacheData) {
            let cutoff = Date().addingTimeInterval(-pluggedVehicleCacheInterval)
            let currentCache = cache.filter { $0.value.fetchedAt >= cutoff }
            self.vehicleChargeStates = currentCache.compactMapValues { $0.snapshot }
            self.lastVehicleDataFetchAt = currentCache.mapValues(\.fetchedAt)
        }
        if !Self.isRunningTests,
           let infoData = UserDefaults.standard.data(forKey: Self.vehicleInfoCacheKey),
           let cache = try? JSONDecoder().decode([String: CachedVehicleInfo].self, from: infoData) {
            self.vehicleInfoCache = cache
            let cutoff = Date().addingTimeInterval(-vehicleInfoPolicy.displayLifetime)
            self.vehicleInfo = cache.compactMapValues { entry in
                guard let fetchedAt = entry.fetchedAt, fetchedAt >= cutoff else { return nil }
                return entry.info
            }
        }
    }

    convenience init(localURLSession: URLSession) {
        self.init()
        self.localURLSession = localURLSession
    }

    /// Tests point Fleet calls at a stub session.
    convenience init(fleetURLSession: URLSession) {
        self.init()
        self.fleetURLSession = fleetURLSession
    }

    private func persistVehicleChargeCache() {
        let cache = lastVehicleDataFetchAt.reduce(into: [String: CachedVehicleChargeSnapshot]()) { result, entry in
            result[entry.key] = CachedVehicleChargeSnapshot(
                snapshot: vehicleChargeStates[entry.key],
                fetchedAt: entry.value
            )
        }

        if let cacheData = try? JSONEncoder().encode(cache) {
            UserDefaults.standard.set(cacheData, forKey: Self.vehicleChargeCacheKey)
        }
    }

    private func clearVehicleScopeForbiddenConnections() {
        let forbiddenVINs = vehicleDataForbiddenForCurrentConnection
        vehicleDataHandledForCurrentConnection.subtract(forbiddenVINs)
        for vin in forbiddenVINs {
            lastVehicleDataAttemptAt.removeValue(forKey: vin)
        }
        vehicleDataForbiddenForCurrentConnection.removeAll()
    }

    func clearVehicleChargeCache() {
        vehicleChargeCacheGeneration &+= 1
        connectedVehiclesCheckedAt = nil
        paintFetchBlockedUntil.removeAll()
        vehicleChargeStates.removeAll()
        lastVehicleDataFetchAt.removeAll()
        lastVehicleDataAttemptAt.removeAll()
        vehicleDataHandledForCurrentConnection.removeAll()
        vehicleDataForbiddenForCurrentConnection.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.vehicleChargeCacheKey)
        vehicleInfo.removeAll()
        vehicleInfoCache.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.vehicleInfoCacheKey)
    }

    private func removeExpiredVehicleChargeCache(at now: Date) {
        let expiredVINs = lastVehicleDataFetchAt.compactMap { vin, fetchedAt in
            now.timeIntervalSince(fetchedAt) >= pluggedVehicleCacheInterval ? vin : nil
        }
        guard !expiredVINs.isEmpty else { return }

        for vin in expiredVINs where !vehicleDataFetchesInFlight.contains(vin) {
            vehicleChargeStates.removeValue(forKey: vin)
            lastVehicleDataFetchAt.removeValue(forKey: vin)
        }
        persistVehicleChargeCache()
    }

    private func persistLastChargingWallConnectorVIN(from wallConnectors: [WallConnector]) {
        guard let vin = GaragePresentation.chargingVIN(wallConnectors: wallConnectors), !vin.isEmpty else {
            return
        }

        lastChargingWallConnectorVIN = vin
        UserDefaults.standard.set(vin, forKey: "lastChargingWallConnectorVIN")
    }

    // MARK: - Login Methods

    // Logs in based on the selected login mode
    func login(completion: @escaping (Bool) -> Void) {
        guard !isDemoMode else {
            errorMessage = nil
            completion(false) // No authenticated connection or follow-on requests in demo mode.
            return
        }
        switch loginMode {
        case .local:
            if ipAddress.isEmpty || password.isEmpty {
                errorMessage = "Missing IP address or password for local login"
                completion(false)
                return
            }
            localLogin(ipAddress: ipAddress, password: password, completion: completion)
        case .fleetAPI:
            completion(loginWithTeslaFleetAPI(isAutomaticPrompt: true))
        }
    }

    @discardableResult
    func startFleetLoginManually() -> Bool {
        loginWithTeslaFleetAPI(isAutomaticPrompt: false, promptMissingScopes: true)
    }

    // MARK: - Local Login

    private func localLogin(ipAddress: String, password: String, completion: @escaping (Bool) -> Void) {
        guard !isDemoMode else {
            completion(false)
            return
        }
        // Fleet-mode island commands also authenticate with the local Gateway.
        // Reject a changed connection, rather than requiring Local display mode.
        let requestedLoginMode = loginMode
        guard let url = URL(string: "https://\(ipAddress)/api/login/Basic") else {
            errorMessage = "Invalid login URL"
            completion(false)
            return
        }

        let loginPayload: [String: Any] = [
            "username": "customer",
            "password": password,
            "email": username,
            "force_sm_off": false
        ]

        guard let jsonData = try? JSONSerialization.data(withJSONObject: loginPayload) else {
            errorMessage = "Failed to serialize login payload"
            completion(false)
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = jsonData

        localURLSession.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self else { return }
            if let error = error {
                DispatchQueue.main.async {
                    guard !self.isDemoMode, self.loginMode == requestedLoginMode, self.ipAddress == ipAddress else {
                        completion(false)
                        return
                    }
                    self.errorMessage = "Login failed: \(error.localizedDescription)"
                    completion(false)
                }
                return
            }

            if let httpResponse = response as? HTTPURLResponse,
               HTTPCookie.cookies(withResponseHeaderFields: httpResponse.allHeaderFields as? [String: String] ?? [:], for: url).contains(where: { $0.name == "AuthCookie" }) {
                DispatchQueue.main.async {
                    guard !self.isDemoMode, self.loginMode == requestedLoginMode, self.ipAddress == ipAddress else {
                        completion(false)
                        return
                    }
                    completion(true) // Success
                }
            } else {
                DispatchQueue.main.async {
                    guard !self.isDemoMode, self.loginMode == requestedLoginMode, self.ipAddress == ipAddress else {
                        completion(false)
                        return
                    }
                    self.errorMessage = "Login failed: No AuthCookie received"
                    completion(false)
                }
            }
        }.resume()
    }

    // MARK: - Tesla Fleet API Login

    @discardableResult
    private func loginWithTeslaFleetAPI(isAutomaticPrompt: Bool = false, promptMissingScopes: Bool = false) -> Bool {
        if isAutomaticPrompt {
            guard !hasAttemptedAutomaticFleetLogin else { return false }
            hasAttemptedAutomaticFleetLogin = true
        }

        guard !isPresentingFleetLogin else { return false }

        let state = UUID().uuidString
        var authURLComponents = URLComponents(string: "https://auth.tesla.com/oauth2/v3/authorize")
        authURLComponents?.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scopes),
            URLQueryItem(name: "state", value: state)
        ]
        if promptMissingScopes {
            authURLComponents?.queryItems?.append(URLQueryItem(name: "prompt_missing_scopes", value: "true"))
        }

        guard let authURL = authURLComponents?.url else {
            errorMessage = "Invalid authorization URL"
            return false
        }

        isPresentingFleetLogin = true
        let authSession = ASWebAuthenticationSession(url: authURL, callbackURLScheme: "powerwalltv") { [weak self] callbackURL, error in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.isPresentingFleetLogin = false
                self.activeAuthSession = nil
            }

            if let error = error {
                DispatchQueue.main.async {
                    self.errorMessage = "Login failed: \(error.localizedDescription)"
                }
                return
            }

            guard let callbackURL = callbackURL,
                  let code = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "code" })?.value else {
                DispatchQueue.main.async {
                    self.errorMessage = "Failed to retrieve authorization code"
                }
                return
            }
            self.exchangeCodeForToken(code: code)
        }
#if os(macOS) || os(iOS)
        authSession.presentationContextProvider = authPresentationContextProvider
#endif
        activeAuthSession = authSession
        guard authSession.start() else {
            isPresentingFleetLogin = false
            activeAuthSession = nil
            return false
        }
        return true
    }

    private func exchangeCodeForToken(code: String) {
        guard let tokenURL = URL(string: "https://fleet-auth.prd.vn.cloud.tesla.com/oauth2/v3/token") else {
            errorMessage = "Invalid token URL"
            return
        }

        let usedAudience = fleetBaseURL

        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let body = "grant_type=authorization_code&client_id=\(clientID)&client_secret=\(clientSecret)&code=\(code)&redirect_uri=\(redirectURI)&audience=\(fleetBaseURL)"
        request.httpBody = body.data(using: .utf8)

        fleetURLSession.dataTask(with: request) { [weak self] data, _, error in
            guard let self = self else { return }
            if let error = error {
                DispatchQueue.main.async {
                    self.errorMessage = "Token exchange failed: \(error.localizedDescription)"
                }
                return
            }

            guard let data = data,
                  let tokenResponse = try? JSONDecoder().decode(TokenResponse.self, from: data) else {
                DispatchQueue.main.async {
                    self.errorMessage = "Failed to decode token response"
                }
                return
            }

            DispatchQueue.main.async {
                self.accessToken = tokenResponse.access_token
                self.hasAttemptedAutomaticFleetLogin = false
                self.hasShownVehicleScopeWarning = false
                self.fleetCommandPermissionWarning = nil
                // Save the accessToken to Keychain
                KeychainWrapper.standard.set(tokenResponse.access_token, forKey: "fleetAPI_accessToken")
                if let refreshToken = tokenResponse.refresh_token {
                    KeychainWrapper.standard.set(refreshToken, forKey: "fleetAPI_refreshToken")
                }
                if let expiresIn = tokenResponse.expires_in {
                    let expirationDate = Date().addingTimeInterval(TimeInterval(expiresIn))
                    UserDefaults.standard.set(expirationDate, forKey: "fleetAPI_tokenExpiration")
                }
                self.resolveRegionBaseURL()
                if self.fleetBaseURL != usedAudience {
                    // Clear tokens and re-login with correct audience
                    self.accessToken = ""
                    KeychainWrapper.standard.set("", forKey: "fleetAPI_accessToken")
                    KeychainWrapper.standard.set("", forKey: "fleetAPI_refreshToken")
                    UserDefaults.standard.removeObject(forKey: "currentEnergySiteIndex")
                    UserDefaults.standard.removeObject(forKey: "fleetAPI_tokenExpiration")
                    self.loginWithTeslaFleetAPI()
                } else {
                    self.clearVehicleScopeForbiddenConnections()
                    self.fetchEnergyProducts()
                }
            }
        }.resume()
    }

    private func refreshAccessToken() {
        guard let refreshToken = KeychainWrapper.standard.string(forKey: "fleetAPI_refreshToken") else {
            errorMessage = "No refresh token available"
            loginWithTeslaFleetAPI() // Fallback to full login
            return
        }

        guard let tokenURL = URL(string: "https://fleet-auth.prd.vn.cloud.tesla.com/oauth2/v3/token") else {
            errorMessage = "Invalid token URL"
            return
        }

        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let body = "grant_type=refresh_token&client_id=\(clientID)&client_secret=\(clientSecret)&refresh_token=\(refreshToken)"
        request.httpBody = body.data(using: .utf8)

        fleetURLSession.dataTask(with: request) { [weak self] data, _, error in
            guard let self = self else { return }
            if let error = error {
                DispatchQueue.main.async {
                    self.errorMessage = "Token refresh failed: \(error.localizedDescription)"
                    self.loginWithTeslaFleetAPI() // Fallback to full login
                }
                return
            }

            guard let data = data,
                  let tokenResponse = try? JSONDecoder().decode(TokenResponse.self, from: data) else {
                DispatchQueue.main.async {
                    self.errorMessage = "Failed to decode token response"
                    self.loginWithTeslaFleetAPI()
                }
                return
            }

            DispatchQueue.main.async {
                self.accessToken = tokenResponse.access_token
                self.hasShownVehicleScopeWarning = false
                self.fleetCommandPermissionWarning = nil
                KeychainWrapper.standard.set(tokenResponse.access_token, forKey: "fleetAPI_accessToken")
                if let refreshToken = tokenResponse.refresh_token { // Some APIs issue new refresh tokens
                    KeychainWrapper.standard.set(refreshToken, forKey: "fleetAPI_refreshToken")
                }
                if let expiresIn = tokenResponse.expires_in {
                    let expirationDate = Date().addingTimeInterval(TimeInterval(expiresIn))
                    UserDefaults.standard.set(expirationDate, forKey: "fleetAPI_tokenExpiration")
                }
                self.resolveRegionBaseURL()
                self.fetchFleetAPIData() // Retry the failed request
            }
        }.resume()
    }

    private func resolveRegionBaseURL() {
        if Self.isRunningTests { return }
        if fleetRegionResolved || accessToken.isEmpty { return }

        let candidates = [
            "https://fleet-api.prd.na.vn.cloud.tesla.com",
            "https://fleet-api.prd.eu.vn.cloud.tesla.com"
        ]

        for base in candidates {
            var request = URLRequest(url: URL(string: "\(base)/api/1/users/region")!)
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

            let semaphore = DispatchSemaphore(value: 0)

            fleetURLSession.dataTask(with: request) { data, resp, err in
                defer { semaphore.signal() }

                let http = resp as? HTTPURLResponse
                let code = http?.statusCode ?? -1
                #if DEBUG
                print("Region probe → \(base) status=\(code) error=\(String(describing: err))")
                #endif

                guard err == nil, code == 200, let data = data else {
                    // Log body for non-200s too
                    #if DEBUG
                    if let data = data {
                        print("Region probe body (\(base)):\n", String(data: data, encoding: .utf8) ?? data.map { String(format:"%02x", $0) }.joined())
                    }
                    #endif
                    return
                }

                do {
                    let info = try JSONDecoder().decode(RegionResponse.self, from: data)
                    if let url = info.response.fleet_api_base_url, !url.isEmpty {
                        DispatchQueue.main.async {
                            self.fleetBaseURL = url
                            self.fleetRegionResolved = true
                            UserDefaults.standard.set(self.fleetBaseURL, forKey: "fleetBaseURL")
                            #if DEBUG
                            print("Resolved fleet base URL → \(url)")
                            #endif
                        }
                    } else {
                        #if DEBUG
                        print("Decoded RegionResponse but fleet_api_base_url was empty/null")
                        #endif
                    }
                } catch {
                    #if DEBUG
                    print("Region decode failed: \(error)")
                    print("Raw body:\n", String(data: data, encoding: .utf8) ?? data.map { String(format:"%02x", $0) }.joined())
                    #endif
                }
            }.resume()

            _ = semaphore.wait(timeout: .now() + 2) // quick try

            if fleetRegionResolved { break }
        }
    }

    private func fetchEnergyProducts() {
        if accessToken.isEmpty {
            errorMessage = "No access token available"
            return
        }

        guard let url = URL(string: "\(fleetBaseURL)/api/1/products") else {
            errorMessage = "Invalid products URL"
            return
        }

        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        fleetURLSession.dataTaskPublisher(for: request)
            .map { $0.data }
            .decode(type: ProductsResponse.self, decoder: JSONDecoder())
            .receive(on: DispatchQueue.main)
            .sink { [weak self] completionResult in
                if case .failure(let error) = completionResult {
                    self?.errorMessage = "Failed to fetch products: \(error.localizedDescription)"
                }
            } receiveValue: { [weak self] productsResponse in
                guard let self = self else { return }
                let energySites = productsResponse.response.filter { $0.energySiteId != nil }
                if self.showVehicles {
                    self.mergeVehicles(productsResponse.response.compactMap(\.fleetVehicle))
                    self.fetchListedVehicleDataIfNeeded(force: true)
                }
                self.energySites = energySites
                if energySites.isEmpty {
                    self.errorMessage = "No energy products found"
                } else {
                    // Adjust index if out of bounds
                    if self.currentEnergySiteIndex >= energySites.count {
                        self.currentEnergySiteIndex = 0
                        UserDefaults.standard.set(0, forKey: "currentEnergySiteIndex")
                    }
                    self.fetchData()
                }
            }
            .store(in: &cancellables)
    }

    /// Writes the figures the home screen is showing so the widget can draw them without the scene.
    func publishEnergyWidget() {
        let vehicle = data?.wallConnectors.reduce(0.0) { $0 + ($1.wallConnectorPower ?? 0) } ?? 0
        let reading = EnergyWidgetReading(
            solarWatts: data?.solar.instantPower,
            homeWatts: data.map { $0.load.instantPower - vehicle },
            batteryWatts: data?.battery.instantPower,
            gridWatts: data?.site.instantPower,
            siteName: siteName,
            updatedAt: Date(),
            showLessPrecision: showLessPrecision,
            batteryPercent: batteryPercentage?.percentage
        )
        EnergyWidgetStore.save(reading)
        #if canImport(WidgetKit) && !os(tvOS)
        WidgetCenter.shared.reloadTimelines(ofKind: "PowerwallEnergy")
        #endif
    }

    /// Switches the Fleet home on screen and reloads its live data.
    func selectEnergySite(at index: Int) {
        guard !energySites.isEmpty else { return }
        let next = min(max(index, 0), energySites.count - 1)
        guard next != currentEnergySiteIndex else { return }
        currentEnergySiteIndex = next
        UserDefaults.standard.set(next, forKey: "currentEnergySiteIndex")
        fetchData()
        fetchSolarEnergyToday()
        fetchSiteInfo()
    }

    /// Moves to the next home, wrapping back to the first.
    func cycleEnergySite() {
        guard energySites.count > 1 else { return }
        selectEnergySite(at: (currentEnergySiteIndex + 1) % energySites.count)
    }

    // MARK: - Data Fetching

    func fetchData() {
        self.errorMessage = nil
        self.infoMessage = nil
        guard !isDemoMode else { return }
        switch loginMode {
        case .local:
            // Ensure login before fetching data
            login { success in
                if success, !self.isDemoMode, self.loginMode == .local {
                    self.fetchLocalDataAfterLogin()
                    self.fetchLocalBatteryPercentage()
                    self.fetchLocalGridStatus()
                    self.fetchLocalSiteInfo()
                }
                // If login fails, errorMessage is already set by the login function
            }
        case .fleetAPI:
            if accessToken.isEmpty {
                _ = loginWithTeslaFleetAPI(isAutomaticPrompt: true)
                return
            }
            if let expirationDate = UserDefaults.standard.object(forKey: "fleetAPI_tokenExpiration") as? Date,
               Date() >= expirationDate {
                self.refreshAccessToken()
            }
            self.resolveRegionBaseURL()
            if !self.energySites.isEmpty {
                let currentSite = self.energySites[self.currentEnergySiteIndex]
                if let id = currentSite.energySiteId {
                    let siteId = String(id)
                    self.energySiteId = siteId
                    self.applyEnergySiteDisplayName(for: siteId, preferred: currentSite.energySiteDisplayName)
                    self.fetchFleetAPIData()
                    self.fetchSolarEnergyToday()
                    if self.showVehicles {
                        self.fetchListedVehicleDataIfNeeded()
                    }
                    if self.batteryCount == nil {
                        self.fetchSiteInfo()
                    }
                } else {
                    self.errorMessage = "No energy_site_id on selected product"
                }
            } else {
                self.fetchEnergyProducts()
            }
        }
    }

    private func fetchLocalDataAfterLogin() {
        if ipAddress.isEmpty {
            errorMessage = "Missing IP address"
        }
        guard let url = URL(string: "https://\(ipAddress)/api/meters/aggregates") else {
            errorMessage = "Invalid data URL"
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"

        localURLSession.dataTaskPublisher(for: request)
            .map { $0.data }
            .decode(type: PowerwallData.self, decoder: JSONDecoder())
            .receive(on: DispatchQueue.main)
            .sink { [weak self] completion in
                if case .failure(let error) = completion {
                    self?.errorMessage = "Failed to fetch local data: \(error.localizedDescription)"
                }
            } receiveValue: { [weak self] data in
                guard let self = self else { return }
                self.backupReservePercent = nil
                self.fetchLocalWallConnectorVitalsAndMerge(into: data)
            }
            .store(in: &cancellables)
    }

    private func fetchLocalBatteryPercentage() {
        guard let url = URL(string: "https://\(ipAddress)/api/system_status/soe") else {
            self.errorMessage = "Invalid battery percentage URL"
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"

        localURLSession.dataTaskPublisher(for: request)
            .map { $0.data }
            .decode(type: BatteryPercentage.self, decoder: JSONDecoder())
            .receive(on: DispatchQueue.main)
            .sink { [weak self] completion in
                if case .failure(let error) = completion {
                    self?.errorMessage = "Failed to fetch battery percentage: \(error.localizedDescription)"
                }
            } receiveValue: { [weak self] percentage in
                self?.batteryPercentage = percentage
            }
            .store(in: &cancellables)
    }

    private func fetchLocalGridStatus() {
        guard let url = URL(string: "https://\(ipAddress)/api/system_status/grid_status") else {
            self.errorMessage = "Invalid grid status URL"
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"

        localURLSession.dataTaskPublisher(for: request)
            .map { $0.data }
            .decode(type: GridStatus.self, decoder: JSONDecoder())
            .receive(on: DispatchQueue.main)
            .sink { [weak self] completion in
                if case .failure(let error) = completion {
                    self?.errorMessage = "Failed to fetch grid status: \(error.localizedDescription)"
                }
            } receiveValue: { [weak self] status in
                // Local gateway does not report island_status / storm_mode_active.
                self?.gridStatus = status
                self?.islandStatus = nil
                self?.stormModeActive = false
            }
            .store(in: &cancellables)
    }

    private func fetchLocalSiteInfo() {
        guard let url = URL(string: "https://\(ipAddress)/api/site_info") else {
            self.errorMessage = "Invalid site info URL"
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"

        localURLSession.dataTaskPublisher(for: request)
            .map { $0.data }
            .decode(type: LocalSiteInfo.self, decoder: JSONDecoder())
            .receive(on: DispatchQueue.main)
            .sink { completion in
                if case .failure(let error) = completion {
                    #if DEBUG
                    print("Failed to fetch local site info: \(error.localizedDescription)")
                    #endif
                }
            } receiveValue: { [weak self] siteInfo in
                self?.siteName = siteInfo.energySiteDisplayName
            }
            .store(in: &cancellables)
    }

    /// True when the site is islanded for any reason (outage or intentional off-grid).
    func isOffGrid() -> Bool {
        if let islandStatus {
            switch islandStatus {
            case "off_grid", "off_grid_intentional", "off_grid_unintentional":
                return true
            case "on_grid":
                return false
            default:
                break
            }
        }
        let status = gridStatus?.status ?? ""
        return status == "SystemIslandedActive" || status == "Inactive"
    }

    /// True when islanded due to a utility outage (not user-initiated Go Off-Grid).
    func isGridDown() -> Bool {
        switch islandStatus {
        case "off_grid_unintentional", "off_grid":
            return true
        default:
            return false
        }
    }

    /// Label for the grid metric: GRID, OFF-GRID (intentional), or GRID DOWN (outage).
    func gridLabelText() -> String {
        if isGridDown() {
            return "GRID DOWN"
        }
        if isOffGrid() {
            return "OFF-GRID"
        }
        return "GRID"
    }

    func isStormWatchActive() -> Bool {
        stormModeActive
    }

    func batteryCountString() -> String {
        guard let batteryCount: Double = data?.battery.count else {
            return ""
        }
        if batteryCount == 0 {
            return ""
        }
        return String(format: " · %.0fx", batteryCount)
    }

    func recordRuntimeEstimateBatteryPower(_ watts: Double, at date: Date = Date()) {
        let direction = batteryPowerDirection(watts)
        if let previousDirection = runtimeEstimateBatteryPowerSamples.last.map({ batteryPowerDirection($0.watts) }),
           let direction,
           let previousDirection,
           direction != previousDirection {
            runtimeEstimateBatteryPowerSamples.removeAll()
        }

        runtimeEstimateBatteryPowerSamples.append(BatteryPowerSample(date: date, watts: watts))
        pruneRuntimeEstimateBatteryPowerSamples(now: date)
    }

    func averagedBatteryWattsForRuntimeEstimate(
        currentWatts: Double,
        idleThresholdWatts: Double,
        now: Date = Date()
    ) -> Double? {
        guard abs(currentWatts) > idleThresholdWatts,
              let direction = batteryPowerDirection(currentWatts) else {
            return nil
        }

        pruneRuntimeEstimateBatteryPowerSamples(now: now)

        let cutoff = now.addingTimeInterval(-runtimeEstimateAverageWindow)
        let matchingSamples = runtimeEstimateBatteryPowerSamples.filter { sample in
            sample.date >= cutoff
                && batteryPowerDirection(sample.watts) == direction
                && abs(sample.watts) > idleThresholdWatts
        }

        guard !matchingSamples.isEmpty else {
            return currentWatts
        }

        return matchingSamples.reduce(0) { $0 + $1.watts } / Double(matchingSamples.count)
    }

    private func batteryPowerDirection(_ watts: Double) -> Int? {
        if watts > 0 { return 1 }
        if watts < 0 { return -1 }
        return nil
    }

    private func pruneRuntimeEstimateBatteryPowerSamples(now: Date) {
        let cutoff = now.addingTimeInterval(-runtimeEstimateAverageWindow)
        runtimeEstimateBatteryPowerSamples.removeAll { $0.date < cutoff }
    }

    private func fetchLocalWallConnectorVitalsAndMerge(into base: PowerwallData) {
        let wallConnectorIP = wallConnectorIPAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wallConnectorIP.isEmpty else {
            self.recordRuntimeEstimateBatteryPower(base.battery.instantPower)
            self.data = base
            return
        }

        guard let url = URL(string: "http://\(wallConnectorIP)/api/1/vitals") else {
            self.errorMessage = "Invalid Wall Connector vitals URL"
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"

        localURLSession.dataTaskPublisher(for: request)
            .map { $0.data }
            .decode(type: WallConnectorVitals.self, decoder: JSONDecoder())
            .receive(on: DispatchQueue.main)
            .sink { [weak self] completion in
                guard let self = self else { return }
                if case .failure(let error) = completion {
                    // Don’t wipe existing Powerwall data if WC fails; just attach an error.
                    self.errorMessage = "Failed to fetch Wall Connector vitals: \(error.localizedDescription)"
                }
            } receiveValue: { [weak self] vitals in
                guard let self = self else { return }

                // Map vitals into your existing WallConnector model.
                // vin/din aren't available via vitals; we’ll use the IP as a stable "din".
                let wallConnector = WallConnector(
                    vin: nil,
                    din: wallConnectorIP,
                    wallConnectorState: vitals.fleetWallConnectorState,
                    wallConnectorPower: vitals.wallConnectorPower
                )

                let merged = PowerwallData(
                    battery: base.battery,
                    load: base.load,
                    solar: base.solar,
                    site: base.site,
                    wallConnectors: [wallConnector]
                )

                self.recordRuntimeEstimateBatteryPower(merged.battery.instantPower)
                self.data = merged
            }
            .store(in: &cancellables)
    }

    func goToPreviousDay() {
        currentEndDate = currentEndDate.addingTimeInterval(-24 * 3600) // Subtract 24 hours
        fetchFleetAPIHistory()
    }

    func goToNextDay() {
        let nextEndDate = currentEndDate.addingTimeInterval(24 * 3600) // Add 24 hours
        let now = Date()
        if nextEndDate > now {
            currentEndDate = now // Clamp to current date/time
        } else {
            currentEndDate = nextEndDate
        }
        fetchFleetAPIHistory()
    }

    // Computed property to display the current date label
    var currentDateLabel: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(currentEndDate) {
            return "Today"
        } else if calendar.isDateInYesterday(currentEndDate) {
            return "Yesterday"
        } else {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            return formatter.string(from: currentEndDate)
        }
    }

    // Return 23:59:59 on this day if it's not today so we see full graph data
    private func endOfDayIfNeeded(_ date: Date) -> Date {
        let cal = Calendar.current
        guard !cal.isDateInToday(date) else { return date }

        return cal.date(
            byAdding: DateComponents(day: 1, second: -1),
            to: cal.startOfDay(for: date)
        ) ?? date
    }

    // Updated getHistoryDateRange to use currentEndDate
    private func getHistoryDateRange() -> (start: String, end: String) {
        let effectiveEnd = endOfDayIfNeeded(currentEndDate)
        let end = isoFormatter.string(from: effectiveEnd)
        let start = isoFormatter.string(from: effectiveEnd.addingTimeInterval(-24 * 3600))
        return (start, end)
    }

    private func fetchFleetAPIData() {
        if accessToken == "" {
            errorMessage = "Must log in first"
            return
        }
        guard let energySiteId = energySiteId,
              let url = URL(string: "\(fleetBaseURL)/api/1/energy_sites/\(energySiteId)/live_status") else {
            errorMessage = "No energy site ID, refreshing token"
            return
        }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        fleetURLSession.dataTaskPublisher(for: request)
            .map { $0.data }
            .decode(type: FleetEnergySiteResponse.self, decoder: JSONDecoder())
            .receive(on: DispatchQueue.main)
            .sink { [weak self] completion in
                if case .failure(let error) = completion {
                    if (error as? URLError)?.code == .userAuthenticationRequired {
                        self?.refreshAccessToken() // Attempt to refresh token
                    } else {
                        self?.infoMessage = "Fetching the latest data..."
                    }
                }
            } receiveValue: { [weak self] data in
                guard let self = self else { return }

                let powerwall = PowerwallData(
                    battery: PowerwallData.Battery(instantPower: data.response.batteryPower, count: self.batteryCount ?? 0),
                    load: PowerwallData.Load(instantPower: data.response.loadPower),
                    solar: PowerwallData.Solar(instantPower: data.response.solarPower, energyExported: 0),
                    site: PowerwallData.Site(instantPower: data.response.gridPower),
                    wallConnectors: data.response.wallConnectors
                )
                self.persistLastChargingWallConnectorVIN(from: data.response.wallConnectors)
                self.recordRuntimeEstimateBatteryPower(powerwall.battery.instantPower)
                self.data = powerwall
                self.batteryPercentage = BatteryPercentage(percentage: data.response.batteryPercentage)
                self.gridStatus = GridStatus(status: data.response.gridStatus)
                self.islandStatus = data.response.islandStatus
                self.stormModeActive = data.response.stormModeActive ?? false

                let connectedVINs = self.connectedVehicleVINs(from: data.response.wallConnectors)
                self.fetchFleetVehiclesIfNeeded(for: connectedVINs)
                self.fetchVehicleDataIfNeeded(for: data.response.wallConnectors)
            }
            .store(in: &cancellables)
    }

    private func connectedVehicleVINs(from wallConnectors: [WallConnector]) -> [String] {
        var vins: [String] = []
        var seen = Set<String>()

        for wallConnector in wallConnectors {
            guard wallConnector.isVehicleConnected,
                  let vin = wallConnector.vin?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !vin.isEmpty,
                  seen.insert(vin).inserted else {
                continue
            }
            vins.append(vin)
        }

        return vins
    }

    private func fetchFleetVehiclesIfNeeded(for candidateVINs: [String]) {
        guard !candidateVINs.isEmpty, !accessToken.isEmpty else { return }

        let now = Date()
        let knownVINs = Set(vehicles.map(\.vin))
        let hasMissingVIN = candidateVINs.contains { !knownVINs.contains($0) }
        let isStale = lastVehicleListFetchAt.map { now.timeIntervalSince($0) >= vehicleListRefreshInterval } ?? true

        guard (vehicles.isEmpty || hasMissingVIN || isStale), !isFetchingVehicleList else { return }
        guard let url = URL(string: "\(fleetBaseURL)/api/1/vehicles") else { return }

        isFetchingVehicleList = true
        let requestCacheGeneration = vehicleChargeCacheGeneration
        logVehicleDebug("GET /vehicles start candidateVINs=\(candidateVINs.map(redactedVIN)) knownVehicles=\(vehicles.count)")

        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        fleetURLSession.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self else { return }

            defer {
                DispatchQueue.main.async {
                    self.isFetchingVehicleList = false
                }
            }

            guard requestCacheGeneration == self.vehicleChargeCacheGeneration else { return }

            guard error == nil,
                  let http = response as? HTTPURLResponse,
                  let data = data else {
                self.logVehicleDebug("GET /vehicles failed status=\((response as? HTTPURLResponse)?.statusCode.description ?? "nil") error=\(String(describing: error)) body=\(self.vehicleResponsePreview(from: data))")
                return
            }

            self.logVehicleDebug("GET /vehicles status=\(http.statusCode) bytes=\(data.count)")
            if http.statusCode != 200 {
                self.logVehicleDebug("GET /vehicles non-200 body=\(self.vehicleResponsePreview(from: data))")
            }
            guard self.handleVehicleEndpointStatus(
                http.statusCode,
                cacheGeneration: requestCacheGeneration
            ) else { return }
            do {
                let vehiclesResponse = try JSONDecoder().decode(FleetVehiclesResponse.self, from: data)
                DispatchQueue.main.async {
                    guard requestCacheGeneration == self.vehicleChargeCacheGeneration else { return }
                    self.logVehicleDebug("GET /vehicles decoded count=\(vehiclesResponse.response.count) vins=\(vehiclesResponse.response.map { self.redactedVIN($0.vin) }) states=\(vehiclesResponse.response.map { $0.state ?? "nil" })")
                    self.mergeVehicles(vehiclesResponse.response)
                    self.lastVehicleListFetchAt = now
                    let connectors = self.data?.wallConnectors ?? []
                    self.fetchVehicleDataIfNeeded(for: connectors)
                }
            } catch {
                self.logVehicleDebug("GET /vehicles decode failed error=\(error) body=\(self.vehicleResponsePreview(from: data))")
                return
            }
        }.resume()
    }

    private func mergeVehicles(_ incomingVehicles: [FleetVehicle]) {
        guard !incomingVehicles.isEmpty else { return }

        var vehiclesByVIN = Dictionary(uniqueKeysWithValues: vehicles.map { ($0.vin, $0) })
        var orderedVINs = vehicles.map(\.vin)

        for incomingVehicle in incomingVehicles {
            if let existingVehicle = vehiclesByVIN[incomingVehicle.vin] {
                vehiclesByVIN[incomingVehicle.vin] = existingVehicle.merging(incomingVehicle)
            } else {
                vehiclesByVIN[incomingVehicle.vin] = incomingVehicle
                orderedVINs.append(incomingVehicle.vin)
            }
        }

        vehicles = orderedVINs.compactMap { vehiclesByVIN[$0] }
    }

    private func fetchListedVehicleDataIfNeeded(force: Bool = false) {
        guard showVehicles, !vehicles.isEmpty, !accessToken.isEmpty else { return }

        let vehicleVINs = vehicles
            .map(\.vin)
            .filter { shouldFetchVehicleData(vin: $0, refreshInterval: listedVehicleRefreshInterval, force: force) }

        if !vehicleVINs.isEmpty {
            logVehicleDebug("listed vehicle_data eligible force=\(force) vins=\(vehicleVINs.map(redactedVIN))")
        }

        for (index, vin) in vehicleVINs.enumerated() {
            let delay = listedVehicleRequestSpacing * TimeInterval(index)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self = self,
                      self.showVehicles,
                      self.shouldFetchVehicleData(vin: vin, refreshInterval: self.listedVehicleRefreshInterval, force: force) else {
                    return
                }
                self.fetchVehicleData(vin: vin)
            }
        }
    }

    private func fetchVehicleDataIfNeeded(for wallConnectors: [WallConnector]) {
        let now = Date()
        removeExpiredVehicleChargeCache(at: now)

        let connectedVINs = Set(wallConnectors.compactMap { wallConnector -> String? in
            guard wallConnector.isVehicleConnected else { return nil }
            let vin = wallConnector.vin?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return vin.isEmpty ? nil : vin
        })
        vehicleDataHandledForCurrentConnection.formIntersection(connectedVINs)
        vehicleDataForbiddenForCurrentConnection.formIntersection(connectedVINs)

        guard !wallConnectors.isEmpty, !accessToken.isEmpty else { return }

        let knownVINs = Set(vehicles.map(\.vin))

        for wallConnector in wallConnectors {
            guard wallConnector.isVehicleConnected,
                  let vin = wallConnector.vin?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !vin.isEmpty,
                  knownVINs.contains(vin) else {
                continue
            }

            if vehicleDataFetchesInFlight.contains(vin) {
                continue
            }

            let lastFetch = lastVehicleDataFetchAt[vin]
            if !wallConnector.isVehicleCharging {
                guard !vehicleDataHandledForCurrentConnection.contains(vin) else { continue }

                let hasCurrentCache = lastFetch.map {
                    now.timeIntervalSince($0) < pluggedVehicleCacheInterval
                } ?? false
                if hasCurrentCache {
                    vehicleDataHandledForCurrentConnection.insert(vin)
                    continue
                }
            }

            let isStale = lastFetch.map { now.timeIntervalSince($0) >= vehicleChargingRefreshInterval } ?? true
            let lastAttempt = lastVehicleDataAttemptAt[vin]
            let canRetry = lastAttempt.map { now.timeIntervalSince($0) >= vehicleDataRetryInterval } ?? true
            guard isStale && canRetry else { continue }

            fetchVehicleData(
                vin: vin,
                isOneTimePluggedVehicleFetch: !wallConnector.isVehicleCharging
            )
        }
    }

    private func shouldFetchVehicleData(vin: String, refreshInterval: TimeInterval, force: Bool = false) -> Bool {
        guard !vehicleDataFetchesInFlight.contains(vin) else { return false }

        let now = Date()
        let lastFetch = lastVehicleDataFetchAt[vin]
        let isStale = lastFetch.map { now.timeIntervalSince($0) >= refreshInterval } ?? true
        let lastAttempt = lastVehicleDataAttemptAt[vin]
        let canRetry = lastAttempt.map { now.timeIntervalSince($0) >= vehicleDataRetryInterval } ?? true

        return (force || isStale) && canRetry
    }

    private final class RetryFlag {
        var value = false
    }

    private func vehicleDataURL(vin: String, includeConfiguration: Bool) -> URL? {
        guard var components = URLComponents(string: "\(fleetBaseURL)/api/1/vehicles/\(vin)/vehicle_data") else { return nil }
        if includeConfiguration {
            // Ask for config on the charge request. Some firmware only returns vehicle_config when named,
            // and some reject that legacy endpoint, so a 400 retries without the filter. This never calls wake_up.
            components.queryItems = [URLQueryItem(name: "endpoints", value: "charge_state;vehicle_config;vehicle_state")]
        }
        return components.url
    }

    private func fetchVehicleData(vin: String, isOneTimePluggedVehicleFetch: Bool = false, includeConfiguration: Bool = true) {
        guard !vehicleDataFetchesInFlight.contains(vin) else { return }
        guard let url = vehicleDataURL(vin: vin, includeConfiguration: includeConfiguration) else { return }

        vehicleDataFetchesInFlight.insert(vin)
        lastVehicleDataAttemptAt[vin] = Date()
        let requestCacheGeneration = vehicleChargeCacheGeneration
        logVehicleDebug("GET /vehicles/\(redactedVIN(vin))/vehicle_data start configuration=\(includeConfiguration)")

        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        let retryWithoutConfiguration = RetryFlag()
        fleetURLSession.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self else { return }

            defer {
                let retry = retryWithoutConfiguration.value
                DispatchQueue.main.async {
                    self.vehicleDataFetchesInFlight.remove(vin)
                    if retry {
                        self.fetchVehicleData(
                            vin: vin,
                            isOneTimePluggedVehicleFetch: isOneTimePluggedVehicleFetch,
                            includeConfiguration: false
                        )
                    }
                }
            }

            guard requestCacheGeneration == self.vehicleChargeCacheGeneration else { return }

            guard error == nil,
                  let http = response as? HTTPURLResponse,
                  let data = data else {
                self.logVehicleDebug("GET /vehicles/\(self.redactedVIN(vin))/vehicle_data failed status=\((response as? HTTPURLResponse)?.statusCode.description ?? "nil") error=\(String(describing: error)) body=\(self.vehicleResponsePreview(from: data))")
                return
            }

            self.logVehicleDebug("GET /vehicles/\(self.redactedVIN(vin))/vehicle_data status=\(http.statusCode) bytes=\(data.count)")
            if http.statusCode != 200 {
                self.logVehicleDebug("GET /vehicles/\(self.redactedVIN(vin))/vehicle_data non-200 body=\(self.vehicleResponsePreview(from: data))")
            }
            if includeConfiguration && http.statusCode == 400 {
                retryWithoutConfiguration.value = true
                return
            }
            if self.vehicleDataResponseIsAsleepOrOffline(statusCode: http.statusCode, data: data) {
                self.logVehicleDebug("GET /vehicles/\(self.redactedVIN(vin))/vehicle_data unavailable because vehicle is asleep/offline")
                DispatchQueue.main.async {
                    guard requestCacheGeneration == self.vehicleChargeCacheGeneration else { return }
                    self.vehicleChargeStates.removeValue(forKey: vin)
                    self.lastVehicleDataFetchAt[vin] = Date()
                    if isOneTimePluggedVehicleFetch {
                        self.vehicleDataHandledForCurrentConnection.insert(vin)
                    }
                    self.persistVehicleChargeCache()
                }
                return
            }
            if http.statusCode == 403, isOneTimePluggedVehicleFetch {
                DispatchQueue.main.async {
                    guard requestCacheGeneration == self.vehicleChargeCacheGeneration else { return }
                    self.vehicleDataHandledForCurrentConnection.insert(vin)
                    self.vehicleDataForbiddenForCurrentConnection.insert(vin)
                }
            }
            guard self.handleVehicleEndpointStatus(
                http.statusCode,
                cacheGeneration: requestCacheGeneration
            ) else { return }
            let vehicleData: VehicleDataResponse
            do {
                vehicleData = try JSONDecoder().decode(VehicleDataResponse.self, from: data)
            } catch {
                self.logVehicleDebug("GET /vehicles/\(self.redactedVIN(vin))/vehicle_data decode failed error=\(error) body=\(self.vehicleResponsePreview(from: data))")
                return
            }

            let appearance = VehicleAppearance(
                vehicleConfig: vehicleData.response.vehicleConfig,
                colorizerRemap: vehicleData.response.vehicleState?.colorizerPaintRemapEnabled ?? false
            )
            PaintDebug.log("vehicle_data (charge) \(PaintDebug.redact(vin)) vehicle_config=\(vehicleData.response.vehicleConfig == nil ? "missing" : "present") exterior_color=\(PaintDebug.raw(appearance.exteriorColor)) paint_color_override=\(PaintDebug.raw(appearance.paintColorOverride)) car_type=\(PaintDebug.raw(appearance.carType)) wheel_type=\(PaintDebug.raw(vehicleData.response.vehicleConfig?.wheelType))")
            guard let chargeState = vehicleData.response.chargeState else {
                self.logVehicleDebug("GET /vehicles/\(self.redactedVIN(vin))/vehicle_data missing charge_state body=\(self.vehicleResponsePreview(from: data))")
                DispatchQueue.main.async {
                    guard requestCacheGeneration == self.vehicleChargeCacheGeneration else { return }
                    self.rememberVehicleAppearance(appearance, for: vin)
                }
                return
            }

            self.logVehicleDebug("GET /vehicles/\(self.redactedVIN(vin))/vehicle_data charge_state battery_level=\(String(describing: chargeState.batteryLevel)) charging_state=\(String(describing: chargeState.chargingState)) minutes_to_full_charge=\(String(describing: chargeState.minutesToFullCharge))")

            let snapshot = VehicleChargeSnapshot(
                batteryLevel: chargeState.batteryLevel,
                chargingState: chargeState.chargingState,
                minutesToFullCharge: chargeState.minutesToFullCharge
            )

            DispatchQueue.main.async {
                guard requestCacheGeneration == self.vehicleChargeCacheGeneration else { return }
                self.rememberVehicleAppearance(appearance, for: vin)
                self.vehicleChargeStates[vin] = snapshot
                self.lastVehicleDataFetchAt[vin] = Date()
                if isOneTimePluggedVehicleFetch {
                    self.vehicleDataHandledForCurrentConnection.insert(vin)
                }
                self.persistVehicleChargeCache()
            }
        }.resume()
    }

    private func handleVehicleEndpointStatus(_ statusCode: Int, cacheGeneration: UInt) -> Bool {
        switch statusCode {
        case 200:
            return true
        case 401:
            DispatchQueue.main.async {
                guard cacheGeneration == self.vehicleChargeCacheGeneration else { return }
                self.refreshAccessToken()
            }
            return false
        case 403:
            DispatchQueue.main.async {
                guard cacheGeneration == self.vehicleChargeCacheGeneration else { return }
                guard !self.hasShownVehicleScopeWarning else { return }
                self.infoMessage = "Re-login to grant vehicle charge data access."
                self.hasShownVehicleScopeWarning = true
            }
            return false
        default:
            return false
        }
    }

    // MARK: Garage products check

    /// Garage tap: asks `/api/1/products` which cars are on the account, then calls `completion` on
    /// the main queue. Products lists cars without waking them, and nothing here calls `vehicle_data`.
    /// An answer younger than `ConnectedVehicleCheck.maxAge` is reused, and taps during a request
    /// share it. Demo, local logins and a missing token complete at once with no request.
    /// A failure leaves `vehicles` as it was, so the garage falls back to what is already known.
    func checkConnectedVehicles(now: Date = Date(), completion: @escaping () -> Void) {
        guard ConnectedVehicleCheck.shouldFetch(
            isDemoMode: isDemoMode,
            isFleetLogin: loginMode == .fleetAPI,
            hasToken: !accessToken.isEmpty,
            checkedAt: connectedVehiclesCheckedAt,
            now: now
        ), let url = URL(string: "\(fleetBaseURL)/api/1/products") else {
            completion()
            return
        }
        connectedVehicleWaiters.append(completion)
        guard connectedVehicleWaiters.count == 1 else { return }

        let requestCacheGeneration = vehicleChargeCacheGeneration
        var request = URLRequest(url: url, timeoutInterval: ConnectedVehicleCheck.timeout)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        logVehicleDebug("GET /products for garage start")

        fleetURLSession.dataTask(with: request) { [weak self] data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode
            let found: [FleetVehicle]? = (error == nil && status == 200)
                ? data.flatMap { try? ProductsResponse.vehicles(from: $0) }
                : nil
            DispatchQueue.main.async {
                guard let self else { return }
                if requestCacheGeneration == self.vehicleChargeCacheGeneration {
                    if let found {
                        self.logVehicleDebug("GET /products for garage vehicles=\(found.count)")
                        for vehicle in found {
                            PaintDebug.log("products \(PaintDebug.redact(vehicle.vin)) color=\(PaintDebug.raw(vehicle.color)) option_codes=\(PaintDebug.raw(vehicle.optionCodes))")
                        }
                        self.mergeVehicles(found)
                        self.connectedVehiclesCheckedAt = now
                    } else {
                        self.logVehicleDebug("GET /products for garage failed status=\(status.map { String($0) } ?? "nil")")
                        if status == 401 { self.refreshAccessToken() }
                    }
                }
                let waiters = self.connectedVehicleWaiters
                self.connectedVehicleWaiters.removeAll()
                waiters.forEach { $0() }
            }
        }.resume()
    }

    // MARK: Showroom paint

    /// Asks `vehicle_data?endpoints=vehicle_config` for an account car whose paint is not known, while
    /// that car is on stage in the showroom. `vehicle_data_cached` never includes `vehicle_config`, and
    /// products `color` and `option_codes` are null or generic, so this is the only reliable paint source
    /// for a car that is not plugged in. It never calls `wake_up`: an asleep car answers 408 and is asked
    /// again later (`VehiclePaintFetchPolicy`). Once the paint and `wheel_type` are saved per VIN it is
    /// never asked again. A car saved before wheels (paint, no `wheelType`) is asked once more, the same
    /// way, and then its wheels are saved too, even when the reply names none.
    func fetchVehiclePaintIfNeeded(vin: String?, now: Date = Date(), withoutFilter: Bool = false) {
        guard !isDemoMode, loginMode == .fleetAPI, !accessToken.isEmpty,
              let vin = vin?.trimmingCharacters(in: .whitespacesAndNewlines), !vin.isEmpty else { return }
        let known = CarShowroom.paintSource(vin: vin, appearances: vehicleAppearances, vehicles: vehicles) != nil
        guard withoutFilter || paintPolicy.shouldFetch(
            hasPaint: known,
            wheelsKnown: storedAppearance(for: vin)?.wheelsKnown ?? false,
            inFlight: paintFetchesInFlight.contains(vin),
            blockedUntil: paintFetchBlockedUntil[vin],
            now: now
        ) else { return }
        guard var components = URLComponents(string: "\(fleetBaseURL)/api/1/vehicles/\(vin)/vehicle_data") else { return }
        if !withoutFilter {
            components.queryItems = [URLQueryItem(name: "endpoints", value: "vehicle_config")]
        }
        guard let url = components.url else { return }
        paintFetchesInFlight.insert(vin)
        let requestCacheGeneration = vehicleChargeCacheGeneration
        PaintDebug.log("vehicle_data paint \(PaintDebug.redact(vin)) start filter=\(withoutFilter ? "none" : "vehicle_config")")
        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        fleetURLSession.dataTask(with: request) { [weak self] data, response, error in
            let http = response as? HTTPURLResponse
            let status = error == nil ? http?.statusCode : nil
            let config = (status == 200 ? data : nil).flatMap { try? JSONDecoder().decode(VehicleDataResponse.self, from: $0) }?.response
            DispatchQueue.main.async {
                guard let self else { return }
                self.paintFetchesInFlight.remove(vin)
                guard requestCacheGeneration == self.vehicleChargeCacheGeneration else { return }
                let appearance = config.map {
                    VehicleAppearance(
                        vehicleConfig: $0.vehicleConfig,
                        colorizerRemap: $0.vehicleState?.colorizerPaintRemapEnabled ?? false
                    )
                }
                PaintDebug.log("vehicle_data paint \(PaintDebug.redact(vin)) status=\(status.map { String($0) } ?? "nil") vehicle_config=\(config?.vehicleConfig == nil ? "missing" : "present") exterior_color=\(PaintDebug.raw(appearance?.exteriorColor)) paint_color_override=\(PaintDebug.raw(appearance?.paintColorOverride)) car_type=\(PaintDebug.raw(appearance?.carType)) wheel_type=\(PaintDebug.raw(config?.vehicleConfig?.wheelType))")
                if status == 400 && !withoutFilter {
                    // Some firmware rejects the endpoints filter. One plain retry.
                    self.fetchVehiclePaintIfNeeded(vin: vin, now: now, withoutFilter: true)
                    return
                }
                if status == 401 { self.refreshAccessToken() }
                // A `vehicle_config` with no paint still settles the wheels, so it is saved.
                if let appearance, appearance.wheelsKnown {
                    self.rememberVehicleAppearance(appearance, for: vin)
                }
                let settled = CarShowroom.paintSource(vin: vin, appearances: self.vehicleAppearances, vehicles: self.vehicles) != nil
                    && self.storedAppearance(for: vin)?.wheelsKnown == true
                if settled {
                    self.paintFetchBlockedUntil.removeValue(forKey: vin)
                } else {
                    let retryAfter = http?.value(forHTTPHeaderField: "Retry-After").flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) }
                    let wait = self.paintPolicy.wait(afterStatus: status, retryAfter: retryAfter)
                    self.paintFetchBlockedUntil[vin] = Date().addingTimeInterval(wait)
                    PaintDebug.log("vehicle_data paint \(PaintDebug.redact(vin)) no paint or wheels yet, next try in \(Int(wait / 60)) min")
                }
            }
        }.resume()
    }

    /// `-debugPaint YES`: one line per car shown in the showroom.
    func logShowroomPaint(for car: CarShowroomRequest) {
        PaintDebug.log(CarShowroom.paintReport(for: car, appearances: vehicleAppearances, vehicles: vehicles))
    }

    // MARK: Showroom vehicle info

    /// Memory copy first, then the disk copy loaded at launch. Nil after a day, or for an unknown VIN.
    func vehicleInfo(for vin: String?) -> VehicleInfo? {
        guard let vin = vin?.trimmingCharacters(in: .whitespacesAndNewlines), !vin.isEmpty else { return nil }
        if let exact = vehicleInfo[vin] { return exact }
        return vehicleInfo.first { $0.key.caseInsensitiveCompare(vin) == .orderedSame }?.value
    }

    /// Called by the open showroom about once a minute. Makes at most one `vehicle_data_cached` call,
    /// and only when `vehicleInfoPolicy` says this car is due. Never wakes the car. Demo makes no calls.
    func refreshVehicleInfoIfDue(vin: String?, now: Date = Date()) {
        guard !isDemoMode, loginMode == .fleetAPI, !accessToken.isEmpty,
              let vin = vin?.trimmingCharacters(in: .whitespacesAndNewlines), !vin.isEmpty,
              !vehicleInfoFetchesInFlight.contains(vin) else { return }
        let state = vehicleInfoCache[vin]?.refresh ?? VehicleInfoRefreshState()
        guard vehicleInfoPolicy.shouldFetch(state, now: now),
              let url = URL(string: "\(fleetBaseURL)/api/1/vehicles/\(vin)/vehicle_data_cached") else { return }

        vehicleInfoFetchesInFlight.insert(vin)
        let requestCacheGeneration = vehicleChargeCacheGeneration
        logVehicleDebug("GET /vehicles/\(redactedVIN(vin))/vehicle_data_cached start")
        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        fleetURLSession.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            let http = response as? HTTPURLResponse
            let outcome: VehicleInfoFetchOutcome
            if error == nil, let http, let data {
                outcome = VehicleInfoFetchOutcome.classify(
                    statusCode: http.statusCode,
                    data: data,
                    retryAfterHeader: http.value(forHTTPHeaderField: "Retry-After")
                )
            } else {
                outcome = .failed
            }
            self.logVehicleDebug("GET /vehicles/\(self.redactedVIN(vin))/vehicle_data_cached status=\(http?.statusCode.description ?? "nil") outcome=\(outcome.debugName)")
            if let status = http?.statusCode, status == 401 || status == 403 {
                _ = self.handleVehicleEndpointStatus(status, cacheGeneration: requestCacheGeneration)
            }
            DispatchQueue.main.async {
                self.vehicleInfoFetchesInFlight.remove(vin)
                guard requestCacheGeneration == self.vehicleChargeCacheGeneration else { return }
                let finishedAt = Date()
                var entry = self.vehicleInfoCache[vin] ?? CachedVehicleInfo(info: nil, fetchedAt: nil, refresh: VehicleInfoRefreshState())
                entry.refresh = self.vehicleInfoPolicy.record(outcome, into: entry.refresh, at: finishedAt)
                if case .fresh(let info) = outcome {
                    entry.info = info
                    entry.fetchedAt = finishedAt
                    self.vehicleInfo[vin] = info
                    // vehicle_config paint, when the cached body has it, repaints the showroom car
                    // and is saved per VIN so the next open draws the right colour at once.
                    if let appearance = info.appearance {
                        self.rememberVehicleAppearance(appearance, for: vin)
                    }
                    PaintDebug.log("vehicle_data_cached \(PaintDebug.redact(vin)) vehicle_config=\(info.appearance == nil ? "missing (Tesla documents it never sends it)" : "present")")
                    // Same numbers the live charge call stores, so the title lines agree with the panel.
                    if info.batteryLevel != nil || info.chargingState != nil {
                        self.vehicleChargeStates[vin] = info.chargeSnapshot
                    }
                }
                self.vehicleInfoCache[vin] = entry
                self.persistVehicleInfoCache()
            }
        }.resume()
    }

    private func persistVehicleInfoCache() {
        if let data = try? JSONEncoder().encode(vehicleInfoCache) {
            UserDefaults.standard.set(data, forKey: Self.vehicleInfoCacheKey)
        }
    }

    private func fetchPowerHistory(completion: @escaping (Result<[HistoricalDataPoint], Error>) -> Void) {
        guard let energySiteId = energySiteId else {
            completion(.failure(NSError(domain: "Missing energySiteId", code: 0, userInfo: nil)))
            return
        }

        let (start, end) = getHistoryDateRange()
        let timeZone = TimeZone.current.identifier.isEmpty ? "Etc/UTC" : TimeZone.current.identifier
        let urlString = "\(fleetBaseURL)/api/1/energy_sites/\(energySiteId)/calendar_history?kind=energy&period=day&start_date=\(start)&end_date=\(end)&time_zone=\(timeZone)"
        guard let url = URL(string: urlString) else {
            completion(.failure(NSError(domain: "Invalid URL", code: 0, userInfo: nil)))
            return
        }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        fleetURLSession.dataTask(with: request) { data, response, error in
            if let error = error {
                completion(.failure(error))
                return
            }
            guard let data = data else {
                completion(.failure(NSError(domain: "No data", code: 0, userInfo: nil)))
                return
            }
            do {
                let powerResponse = try JSONDecoder().decode(PowerHistoryResponse.self, from: data)
                let dataPoints = powerResponse.response.time_series.map { point in
                    HistoricalDataPoint(
                        date: self.isoFormatter.date(from: point.timestamp)!,
                        value: point.batteryPower - point.batteryFromSolar - point.batteryFromGrid,
                        from: (point.batteryFromGrid + self.wiggleWatts) > point.batteryFromSolar ? PowerFrom.grid : PowerFrom.solar,
                        to: point.batteryToGrid > self.wiggleWatts ? PowerTo.grid : PowerTo.home,
                        source: nil
                    )
                }
                let solarPoints = powerResponse.response.time_series.map { point in
                    HistoricalDataPoint(
                        date: self.isoFormatter.date(from: point.timestamp)!,
                        value: point.solarEnergyExported ?? 0,
                        from: PowerFrom.solar,
                        to: PowerTo.home,
                        source: .solar
                    )
                }
                let homePoints = powerResponse.response.time_series.map { point in
                    let fromGrid = point.consumerEnergyImportedFromGrid ?? 0
                    let fromSolar = point.consumerEnergyImportedFromSolar ?? 0
                    let fromBattery = point.consumerEnergyImportedFromBattery ?? 0
                    let totalHome = fromGrid + fromSolar + fromBattery
                    let source: PowerSource? = {
                        if fromSolar >= fromGrid && fromSolar >= fromBattery { return .solar }
                        if fromBattery >= fromGrid { return .battery }
                        if fromGrid > 0 { return .grid }
                        return nil
                    }()
                    return HistoricalDataPoint(
                        date: self.isoFormatter.date(from: point.timestamp)!,
                        value: totalHome > 0 ? totalHome : (point.consumerEnergyImported ?? 0),
                        from: nil,
                        to: nil,
                        source: source
                    )
                }
                let gridPoints = powerResponse.response.time_series.map { point in
                    let exportedFromSolar = point.gridEnergyExportedFromSolar ?? 0
                    let exportedFromBattery = point.batteryToGrid
                    let exportedTotal = exportedFromSolar + exportedFromBattery
                    let exported = exportedTotal > 0 ? exportedTotal : (point.gridEnergyExported ?? 0)
                    let source: PowerSource? = {
                        if exportedFromSolar > 0 || exportedFromBattery > 0 {
                            return exportedFromSolar >= exportedFromBattery ? .solar : .battery
                        }
                        if (point.gridEnergyImported ?? 0) > 0 { return .grid }
                        return nil
                    }()
                    return HistoricalDataPoint(
                        date: self.isoFormatter.date(from: point.timestamp)!,
                        value: (point.gridEnergyImported ?? 0) - exported,
                        from: PowerFrom.grid,
                        to: PowerTo.home,
                        source: source
                    )
                }
                DispatchQueue.main.async {
                    self.solarPowerHistory = solarPoints
                    self.homePowerHistory = homePoints
                    self.gridPowerHistory = gridPoints
                }
                completion(.success(dataPoints))
            } catch {
                completion(.failure(error))
            }
        }.resume()
    }

    func fetchSolarEnergyToday() {
        guard !isDemoMode else { return }
        guard let energySiteId = energySiteId else { return }

        // UTC timestamps in ISO-8601 so we match the cloud API
        let startOfDay = Calendar.current.startOfDay(for: Date())
        let start = isoFormatter.string(from: startOfDay)
        let end   = isoFormatter.string(from: Date())
        let tz    = TimeZone.current.identifier.isEmpty ? "Etc/UTC" : TimeZone.current.identifier

        let urlStr = """
            \(fleetBaseURL)/api/1/energy_sites/\
            \(energySiteId)/calendar_history?kind=energy&period=day&\
            start_date=\(start)&end_date=\(end)&time_zone=\(tz)
            """
        guard let url = URL(string: urlStr) else { return }

        var req = URLRequest(url: url)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        fleetURLSession.dataTask(with: req) { [weak self] data, _, error in
            guard let data = data,
                  let payload = try? JSONDecoder().decode(PowerHistoryResponse.self, from: data)
            else { return }

            let totalWh = payload.response.time_series.reduce(0) { $0 + ($1.solarEnergyExported ?? 0) }

            DispatchQueue.main.async { self?.solarEnergyTodayWh = totalWh }
        }.resume()
    }

    func fetchSiteInfo() {
        guard !isDemoMode else { return }
        guard let energySiteId = energySiteId else { return }
        let requestedEnergySiteId = energySiteId

        let urlStr = "\(fleetBaseURL)/api/1/energy_sites/\(energySiteId)/site_info"
        guard let url = URL(string: urlStr) else { return }

        var req = URLRequest(url: url)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        fleetURLSession.dataTask(with: req) { [weak self] data, _, error in
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let data = data,
                  let payload = try? decoder.decode(SiteInfoResponse.self, from: data)
            else { return }

            DispatchQueue.main.async {
                guard let self, self.energySiteId == requestedEnergySiteId else { return }

                self.batteryCount = payload.response.batteryCount
                self.backupReservePercent = payload.response.backupReservePercent
                self.version = payload.response.version
                self.installationDate = payload.response.installationDate
                self.garageSolar = GarageSolar.resolve(
                    hasSolar: payload.response.components?.solar,
                    solarType: payload.response.components?.solarType
                )
                if let siteName = payload.response.energySiteDisplayName {
                    self.applyEnergySiteDisplayName(for: requestedEnergySiteId, preferred: siteName)
                }
            }
        }.resume()
    }

    private func applyEnergySiteDisplayName(for siteId: String, preferred siteName: String?) {
        if let siteName {
            energySiteNameCache[siteId] = siteName
            UserDefaults.standard.set(energySiteNameCache, forKey: "fleetEnergySiteNames")
            self.siteName = siteName
            return
        }

        self.siteName = energySiteNameCache[siteId]
    }

    func setPowerwallOperationMode(
        _ mode: PowerwallOperationMode,
        energySiteId targetEnergySiteId: String? = nil,
        retryCount: Int = 3,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        if mode.islandModeValue != nil {
            if let targetEnergySiteId, targetEnergySiteId != energySiteId {
                completion(.failure(NSError(domain: "Powerwall Gateway", code: 0, userInfo: [
                    NSLocalizedDescriptionKey: "Select Energy Site \(targetEnergySiteId) before running an Off-Grid or On-Grid schedule. Local Gateway commands cannot target a Fleet home ID directly."
                ])))
                return
            }
            setPowerwallIslandMode(mode, retryCount: retryCount, completion: completion)
            return
        }

        if accessToken.isEmpty {
            completion(.failure(NSError(domain: "Fleet API", code: 0, userInfo: [
                NSLocalizedDescriptionKey: "Must log in first"
            ])))
            return
        }

        guard let energySiteId = targetEnergySiteId ?? energySiteId,
              let url = URL(string: "\(fleetBaseURL)/api/1/energy_sites/\(energySiteId)/operation") else {
            completion(.failure(NSError(domain: "Fleet API", code: 0, userInfo: [
                NSLocalizedDescriptionKey: "No energy site ID"
            ])))
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let fleetOperationValue = mode.fleetOperationValue else {
            completion(.failure(NSError(domain: "Fleet API", code: 0, userInfo: [
                NSLocalizedDescriptionKey: "\(mode.title) is not a Fleet operation mode"
            ])))
            return
        }
        request.httpBody = try? JSONEncoder().encode(["default_real_mode": fleetOperationValue])

        fleetURLSession.dataTask(with: request) { [weak self] data, response, error in
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0

            if statusCode == 401 || statusCode == 403 {
                let warning = "Re-login to grant Powerwall command access for scheduled mode changes."
                DispatchQueue.main.async {
                    self?.fleetCommandPermissionWarning = warning
                    self?.infoMessage = warning
                    completion(.failure(NSError(domain: "Fleet API", code: statusCode, userInfo: [
                        NSLocalizedDescriptionKey: warning
                    ])))
                }
                return
            }

            if let error = error {
                self?.retrySetPowerwallOperationMode(
                    mode,
                    energySiteId: energySiteId,
                    retryCount: retryCount,
                    error: error,
                    completion: completion
                )
                return
            }

            guard (200...299).contains(statusCode) else {
                let message = data.flatMap { String(data: $0, encoding: .utf8) } ?? "HTTP \(statusCode)"
                let apiError = NSError(domain: "Fleet API", code: statusCode, userInfo: [
                    NSLocalizedDescriptionKey: "Operation mode update failed: \(message)"
                ])
                self?.retrySetPowerwallOperationMode(
                    mode,
                    energySiteId: energySiteId,
                    retryCount: retryCount,
                    error: apiError,
                    completion: completion
                )
                return
            }

            DispatchQueue.main.async {
                self?.infoMessage = "Powerwall mode set to \(mode.title)"
                completion(.success(()))
            }
        }.resume()
    }

    private func retrySetPowerwallOperationMode(
        _ mode: PowerwallOperationMode,
        energySiteId: String,
        retryCount: Int,
        error: Error,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard retryCount > 0 else {
            DispatchQueue.main.async {
                completion(.failure(error))
            }
            return
        }

        let attempt = max(1, 4 - retryCount)
        let delay = min(pow(2.0, Double(attempt - 1)), 8.0)
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.setPowerwallOperationMode(
                mode,
                energySiteId: energySiteId,
                retryCount: retryCount - 1,
                completion: completion
            )
        }
    }

    private func setPowerwallIslandMode(
        _ mode: PowerwallOperationMode,
        retryCount: Int,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard let islandModeValue = mode.islandModeValue else {
            completion(.failure(NSError(domain: "Powerwall Gateway", code: 0, userInfo: [
                NSLocalizedDescriptionKey: "\(mode.title) is not an islanding mode"
            ])))
            return
        }

        guard !ipAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !password.isEmpty,
              let url = URL(string: "https://\(ipAddress)/api/v2/islanding/mode") else {
            let message = "\(mode.title) scheduling requires local Gateway IP and password. Tesla Fleet API does not expose Go Off-Grid or Reconnect to Grid."
            DispatchQueue.main.async {
                self.infoMessage = message
            }
            completion(.failure(NSError(domain: "Powerwall Gateway", code: 0, userInfo: [
                NSLocalizedDescriptionKey: message
            ])))
            return
        }

        localLogin(ipAddress: ipAddress, password: password) { [weak self] success in
            guard let self else { return }
            guard success else {
                completion(.failure(NSError(domain: "Powerwall Gateway", code: 0, userInfo: [
                    NSLocalizedDescriptionKey: "Local Gateway login failed"
                ])))
                return
            }

            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONEncoder().encode(["island_mode": islandModeValue])

            self.localURLSession.dataTask(with: request) { [weak self] data, response, error in
                let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0

                if let error {
                    self?.retrySetPowerwallIslandMode(
                        mode,
                        retryCount: retryCount,
                        error: error,
                        completion: completion
                    )
                    return
                }

                guard (200...299).contains(statusCode) else {
                    let message = data.flatMap { String(data: $0, encoding: .utf8) } ?? "HTTP \(statusCode)"
                    let apiError = NSError(domain: "Powerwall Gateway", code: statusCode, userInfo: [
                        NSLocalizedDescriptionKey: "\(mode.title) update failed: \(message)"
                    ])
                    self?.retrySetPowerwallIslandMode(
                        mode,
                        retryCount: retryCount,
                        error: apiError,
                        completion: completion
                    )
                    return
                }

                DispatchQueue.main.async {
                    self?.infoMessage = "Powerwall set to \(mode.title)"
                    completion(.success(()))
                }
            }.resume()
        }
    }

    private func retrySetPowerwallIslandMode(
        _ mode: PowerwallOperationMode,
        retryCount: Int,
        error: Error,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard retryCount > 0 else {
            DispatchQueue.main.async {
                completion(.failure(error))
            }
            return
        }

        let attempt = max(1, 4 - retryCount)
        let delay = min(pow(2.0, Double(attempt - 1)), 8.0)
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.setPowerwallIslandMode(mode, retryCount: retryCount - 1, completion: completion)
        }
    }

    private func fetchSOEHistory(completion: @escaping (Result<[HistoricalDataPoint], Error>) -> Void) {
        guard let energySiteId = energySiteId else {
            completion(.failure(NSError(domain: "Missing energySiteId", code: 0, userInfo: nil)))
            return
        }

        let (start, end) = getHistoryDateRange()
        let urlString = "\(fleetBaseURL)/api/1/energy_sites/\(energySiteId)/calendar_history?kind=soe&period=day&start_date=\(start)&end_date=\(end)&time_zone=Australia/Adelaide"
        guard let url = URL(string: urlString) else {
            completion(.failure(NSError(domain: "Invalid URL", code: 0, userInfo: nil)))
            return
        }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        fleetURLSession.dataTask(with: request) { data, response, error in
            if let error = error {
                completion(.failure(error))
                return
            }
            guard let data = data else {
                completion(.failure(NSError(domain: "No data", code: 0, userInfo: nil)))
                return
            }
            do {
                let soeResponse = try JSONDecoder().decode(SOEHistoryResponse.self, from: data)
                let dataPoints = soeResponse.response.time_series.map { point in
                    HistoricalDataPoint(date: self.isoFormatter.date(from: point.timestamp)!, value: point.soe, from: nil, to: nil, source: nil)
                }
                completion(.success(dataPoints))
            } catch {
                completion(.failure(error))
            }
        }.resume()
    }

    func fetchFleetAPIHistory() {
        if isDemoMode {
            let history = DemoEnergyData.history(endingAt: endOfDayIfNeeded(currentEndDate))
            batteryPowerHistory = history.battery
            batteryPercentageHistory = history.charge
            solarPowerHistory = history.solar
            homePowerHistory = history.home
            gridPowerHistory = history.grid
            return
        }
        fetchPowerHistory { result in
            switch result {
            case .success(let dataPoints):
                DispatchQueue.main.async {
                    self.batteryPowerHistory = dataPoints
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    self.errorMessage = "Failed to fetch battery power history: \(error.localizedDescription)"
                }
            }
        }

        fetchSOEHistory { result in
            switch result {
            case .success(let dataPoints):
                DispatchQueue.main.async {
                    self.batteryPercentageHistory = dataPoints
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    self.errorMessage = "Failed to fetch battery percentage history: \(error.localizedDescription)"
                }
            }
        }
    }

    func fetchElectricityMapsData() {
        guard !isDemoMode else { return }
        let apiKey = electricityMapsAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let zone = electricityMapsZone.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !apiKey.isEmpty, !zone.isEmpty else {
            return
        }

        guard let escapedZone = zone.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://api.electricitymaps.com/v3/home-assistant?zone=\(escapedZone)") else {
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(apiKey, forHTTPHeaderField: "auth-token")

        fleetURLSession.dataTask(with: request) { [weak self] data, _, error in
            guard let self = self else { return }
            guard error == nil, let data = data,
                  let response = try? JSONDecoder().decode(ElectricityMapsResponse.self, from: data) else {
                return
            }

            DispatchQueue.main.async {
                self.gridCarbonIntensity = response.data.carbonIntensity
                self.gridFossilFuelPercentage = response.data.fossilFuelPercentage
            }
        }.resume()
    }
}

// MARK: - Data Models

struct TokenResponse: Codable {
    let access_token: String
    let refresh_token: String?
    let expires_in: Int?
}

struct ProductsResponse: Codable {
    let response: [Product]
    let count: Int?

    /// Cars on the account, in Fleet order, one per VIN. Energy sites are skipped.
    var vehicles: [FleetVehicle] {
        var seen = Set<String>()
        return response.compactMap(\.fleetVehicle).filter { seen.insert($0.vin.uppercased()).inserted }
    }

    static func vehicles(from data: Data) throws -> [FleetVehicle] {
        try JSONDecoder().decode(ProductsResponse.self, from: data).vehicles
    }
}

/// When the showroom asks `vehicle_data?endpoints=vehicle_config` for a car's paint.
struct VehiclePaintFetchPolicy {
    /// 408: the car is asleep or offline. `vehicle_data` never wakes it, so look again later.
    var asleepWait: TimeInterval = 30 * 60
    var failureWait: TimeInterval = 15 * 60
    /// 403, or a 200 with no paint in it: nothing will change soon.
    var refusedWait: TimeInterval = 24 * 60 * 60
    var minimumRateLimitWait: TimeInterval = 15 * 60

    /// `wheelsKnown` false with paint known is a car saved before wheels: one more ask backfills them.
    func shouldFetch(hasPaint: Bool, wheelsKnown: Bool = true, inFlight: Bool, blockedUntil: Date?, now: Date) -> Bool {
        guard !(hasPaint && wheelsKnown), !inFlight else { return false }
        guard let blockedUntil else { return true }
        return now >= blockedUntil
    }

    func wait(afterStatus status: Int?, retryAfter: TimeInterval?) -> TimeInterval {
        switch status {
        case 408: return asleepWait
        case 403, 200, 404, 412: return refusedWait
        case 429: return max(retryAfter ?? 0, minimumRateLimitWait)
        default: return failureWait
        }
    }
}

/// When a garage tap asks `/api/1/products` which cars are on the account. Products lists the
/// account's cars without waking any of them. Demo, local gateway logins and a missing token never ask.
enum ConnectedVehicleCheck {
    /// A tap inside this window reuses the last answer.
    static let maxAge: TimeInterval = 10 * 60
    /// The garage opens with what is known once this passes, even if products has not answered.
    static let timeout: TimeInterval = 4

    static func shouldFetch(
        isDemoMode: Bool,
        isFleetLogin: Bool,
        hasToken: Bool,
        checkedAt: Date?,
        now: Date,
        maxAge: TimeInterval = maxAge
    ) -> Bool {
        guard !isDemoMode, isFleetLogin, hasToken else { return false }
        guard let checkedAt else { return true }
        return now.timeIntervalSince(checkedAt) >= maxAge || now < checkedAt
    }
}

struct FleetVehiclesResponse: Codable {
    let response: [FleetVehicle]
}

private func normalizedSiteName(_ rawValue: String?, siteId: String?) -> String? {
    guard let rawValue else { return nil }

    let name = rawValue
        .components(separatedBy: .whitespacesAndNewlines)
        .filter { !$0.isEmpty }
        .joined(separator: " ")

    guard !name.isEmpty else { return nil }

    if let siteId, name.caseInsensitiveCompare("Energy Site \(siteId)") == .orderedSame {
        return nil
    }

    return name
}

struct TeslaAPIErrorResponse: Codable {
    let error: String
    let errorDescription: String?
    let txid: String?

    enum CodingKeys: String, CodingKey {
        case error
        case errorDescription = "error_description"
        case txid
    }
}

struct FleetVehicle: Codable {
    let vin: String
    let displayName: String?
    let state: String?
    /// Products and `/vehicles` `color`. Often null.
    var color: String? = nil
    /// Products and `/vehicles` `option_codes`, comma separated. Often missing.
    var optionCodes: String? = nil

    enum CodingKeys: String, CodingKey {
        case vin
        case displayName = "display_name"
        case state
        case color
        case optionCodes = "option_codes"
    }

    /// Table paint name from `color`. `option_codes` is decoded for the paint log only: Fleet sends
    /// null or the same generic list for every car, so it is never trusted for paint.
    var paintName: String? {
        TeslaPaint.exteriorColor(productColor: color)
    }

    func merging(_ other: FleetVehicle) -> FleetVehicle {
        FleetVehicle(
            vin: vin,
            displayName: other.displayName ?? displayName,
            state: other.state ?? state,
            color: other.color ?? color,
            optionCodes: other.optionCodes ?? optionCodes
        )
    }
}

struct Product: Codable {
    let deviceType: String?
    let energySiteId: Int?
    let siteName: String?
    let name: String?
    let title: String?
    let vin: String?
    let displayName: String?
    let siteDisplayName: String?
    let state: String?
    var color: String? = nil
    var optionCodes: String? = nil

    enum CodingKeys: String, CodingKey {
        case color
        case optionCodes = "option_codes"
        case deviceType = "device_type"
        case energySiteId = "energy_site_id"
        case siteName = "site_name"
        case name
        case title
        case vin
        case displayName = "display_name"
        case siteDisplayName = "site_display_name"
        case state
    }

    var energySiteDisplayName: String? {
        let id = energySiteId.map(String.init)
        return [
            displayName,
            siteDisplayName,
            name,
            title,
            siteName
        ]
        .compactMap { normalizedSiteName($0, siteId: id) }
        .first
    }

    /// Fleet's products list tags energy sites with `energy_site_id`. Car entries carry a VIN and
    /// usually no `device_type`, so an untyped entry with a VIN and no site counts as a car.
    var fleetVehicle: FleetVehicle? {
        let type = deviceType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        guard type == "vehicle" || (type.isEmpty && energySiteId == nil),
              let normalizedVIN = vin?.trimmingCharacters(in: .whitespacesAndNewlines),
              !normalizedVIN.isEmpty else {
            return nil
        }

        return FleetVehicle(
            vin: normalizedVIN,
            displayName: displayName,
            state: state,
            color: color,
            optionCodes: optionCodes
        )
    }
}

struct FleetEnergySiteResponse: Codable {
    let response: FleetLiveStatus
}

struct FleetLiveStatus: Codable {
    let batteryPower: Double
    let batteryPercentage: Double
    let solarPower: Double
    let loadPower: Double
    let gridPower: Double
    let gridStatus: String
    let islandStatus: String?
    let stormModeActive: Bool?
    let wallConnectors: [WallConnector]

    enum CodingKeys: String, CodingKey {
        case batteryPower = "battery_power"
        case batteryPercentage = "percentage_charged"
        case solarPower = "solar_power"
        case loadPower = "load_power"
        case gridPower = "grid_power"
        case gridStatus = "grid_status"
        case islandStatus = "island_status"
        case stormModeActive = "storm_mode_active"
        case wallConnectors = "wall_connectors"
    }
}

struct WallConnector: Codable {
    let vin: String?
    let din: String?
    let wallConnectorState: Double?
    let wallConnectorPower: Double?

    enum CodingKeys: String, CodingKey {
        case vin
        case din
        case wallConnectorState = "wall_connector_state"
        case wallConnectorPower = "wall_connector_power"
    }
}

extension WallConnector {
    var isVehicleCharging: Bool { wallConnectorState == 1.0 }

    var isVehicleConnected: Bool {
        isVehicleCharging || wallConnectorState == 4.0
    }
}

struct PowerwallData: Codable {
    struct Battery: Codable {
        let instantPower: Double
        let count: Double

        enum CodingKeys: String, CodingKey {
            case instantPower = "instant_power"
            case count = "num_meters_aggregated"
        }
    }
    let battery: Battery

    struct Load: Codable {
        let instantPower: Double

        enum CodingKeys: String, CodingKey {
            case instantPower = "instant_power"
        }
    }
    let load: Load

    struct Solar: Codable {
        let instantPower: Double
        let energyExported: Double

        enum CodingKeys: String, CodingKey {
            case instantPower = "instant_power"
            case energyExported = "energy_exported"
        }
    }
    let solar: Solar

    struct Site: Codable {
        let instantPower: Double

        enum CodingKeys: String, CodingKey {
            case instantPower = "instant_power"
        }
    }
    let site: Site
    let wallConnectors: [WallConnector]

    init(
        battery: Battery,
        load: Load,
        solar: Solar,
        site: Site,
        wallConnectors: [WallConnector]? = []
    ) {
        self.battery = battery
        self.load = load
        self.solar = solar
        self.site = site
        self.wallConnectors = wallConnectors ?? []
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        battery = try c.decode(Battery.self, forKey: .battery)
        load    = try c.decode(Load.self,   forKey: .load)
        solar   = try c.decode(Solar.self,  forKey: .solar)
        site    = try c.decode(Site.self,   forKey: .site)
        wallConnectors = try c.decodeIfPresent([WallConnector].self, forKey: .wallConnectors) ?? []
    }
}

// Data model for battery percentage
struct BatteryPercentage: Codable {
    let percentage: Double
}

// Data model for grid status
struct GridStatus: Codable {
    let status: String

    enum CodingKeys: String, CodingKey {
        case status = "grid_status"
    }
}

struct SiteComponents: Codable {
    let solar: Bool?
    let solarType: String?

    enum CodingKeys: String, CodingKey {
        case solar
        case solarType = "solar_type"
    }
}

struct SiteInfoResponse: Codable {
    let response: SiteInfo
}

struct SiteInfo: Codable {
    let id: String?
    let siteName: String?
    let name: String?
    let title: String?
    let displayName: String?
    let siteDisplayName: String?
    let version: String?
    let batteryCount: Double?
    let backupReservePercent: Double?
    let installationDate: Date?
    let components: SiteComponents?

    enum CodingKeys: String, CodingKey {
        case id
        case siteName = "site_name"
        case name
        case title
        case displayName = "display_name"
        case siteDisplayName = "site_display_name"
        case version
        case batteryCount = "battery_count"
        case backupReservePercent = "backup_reserve_percent"
        case installationDate = "installation_date"
        case components
    }

    var energySiteDisplayName: String? {
        [
            displayName,
            siteDisplayName,
            name,
            title,
            siteName
        ]
        .compactMap { normalizedSiteName($0, siteId: id) }
        .first
    }
}

struct LocalSiteInfo: Codable {
    let siteName: String?

    enum CodingKeys: String, CodingKey {
        case siteName = "site_name"
    }

    var energySiteDisplayName: String? {
        normalizedSiteName(siteName, siteId: nil)
    }
}

// Historical power data from energy_history with kind="power"
struct PowerHistoryResponse: Codable {
    let response: PowerHistory
}

struct PowerHistory: Codable {
    let time_series: [PowerDataPoint]
}

struct PowerDataPoint: Codable {
    let timestamp: String
    let batteryPower: Double
    let batteryFromSolar: Double
    let batteryFromGrid: Double
    let batteryToGrid: Double
    let gridEnergyImported: Double?
    let gridEnergyExported: Double?
    let gridEnergyExportedFromSolar: Double?
    let consumerEnergyImported: Double?
    let consumerEnergyImportedFromGrid: Double?
    let consumerEnergyImportedFromSolar: Double?
    let consumerEnergyImportedFromBattery: Double?
    let solarEnergyExported: Double?

    enum CodingKeys: String, CodingKey {
        case timestamp
        case batteryPower = "battery_energy_exported"
        case batteryFromSolar = "battery_energy_imported_from_solar"
        case batteryFromGrid = "battery_energy_imported_from_grid"
        case batteryToGrid = "grid_energy_exported_from_battery"
        case gridEnergyImported = "grid_energy_imported"
        case gridEnergyExported = "grid_energy_exported"
        case gridEnergyExportedFromSolar = "grid_energy_exported_from_solar"
        case consumerEnergyImported = "consumer_energy_imported"
        case consumerEnergyImportedFromGrid = "consumer_energy_imported_from_grid"
        case consumerEnergyImportedFromSolar = "consumer_energy_imported_from_solar"
        case consumerEnergyImportedFromBattery = "consumer_energy_imported_from_battery"
        case solarEnergyExported  = "solar_energy_exported"
    }
}

struct SOEHistoryResponse: Codable {
    let response: SOEHistory
}

struct SOEHistory: Codable {
    let time_series: [SOEDataPoint]
}

struct SOEDataPoint: Codable {
    let timestamp: String
    let soe: Double
}

enum PowerFrom: String, CaseIterable {
    case grid = "grid"
    case solar = "solar"
}

enum PowerTo: String, CaseIterable {
    case grid = "grid"
    case home = "home"
}

enum PowerSource: String, CaseIterable {
    case grid = "grid"
    case solar = "solar"
    case battery = "battery"
}

struct HistoricalDataPoint {
    let date: Date
    let value: Double
    let from: PowerFrom?
    let to: PowerTo?
    let source: PowerSource?
}

struct BatteryPowerSample {
    let date: Date
    let watts: Double
}

struct RegionResponse: Codable {
    struct RegionInfo: Codable {
        let region: String?
        let fleet_api_base_url: String?
    }
    let response: RegionInfo
}

struct ElectricityMapsResponse: Codable {
    let data: ElectricityMapsData
}

struct VehicleDataResponse: Codable {
    let response: VehicleData
}

struct VehicleData: Codable {
    let chargeState: VehicleChargeState?
    let vehicleConfig: VehicleConfig?
    let vehicleState: VehicleStateInfo?

    enum CodingKeys: String, CodingKey {
        case chargeState = "charge_state"
        case vehicleConfig = "vehicle_config"
        case vehicleState = "vehicle_state"
    }
}

struct VehicleConfig: Codable {
    let exteriorColor: String?
    let paintColorOverride: String?
    let carType: String?
    /// e.g. "Pinwheel18CapKit", "Gemini19". `TeslaWheel.named` maps it to a wheel usdz.
    var wheelType: String? = nil

    enum CodingKeys: String, CodingKey {
        case exteriorColor = "exterior_color"
        case paintColorOverride = "paint_color_override"
        case carType = "car_type"
        case wheelType = "wheel_type"
    }
}

extension VehicleAppearance {
    /// One `vehicle_data` reply's paint, body and wheels. `wheelType` is "" when `vehicle_config` came
    /// back with no `wheel_type`, so the car is not asked again just for wheels, and nil when the reply
    /// had no `vehicle_config` at all.
    init(vehicleConfig: VehicleConfig?, colorizerRemap: Bool) {
        self.init(
            exteriorColor: vehicleConfig?.exteriorColor,
            paintColorOverride: vehicleConfig?.paintColorOverride,
            colorizerRemap: colorizerRemap,
            carType: vehicleConfig?.carType,
            wheelType: vehicleConfig.map { $0.wheelType ?? "" }
        )
    }
}

struct VehicleStateInfo: Codable {
    let colorizerPaintRemapEnabled: Bool?

    enum CodingKeys: String, CodingKey {
        case colorizerPaintRemapEnabled = "colorizer_paint_remap_enabled"
    }
}

struct VehicleChargeState: Codable {
    let batteryLevel: Double?
    let chargingState: String?
    let minutesToFullCharge: Double?

    enum CodingKeys: String, CodingKey {
        case batteryLevel = "battery_level"
        case chargingState = "charging_state"
        case minutesToFullCharge = "minutes_to_full_charge"
    }
}

struct VehicleChargeSnapshot: Codable {
    let batteryLevel: Double?
    let chargingState: String?
    let minutesToFullCharge: Double?
}

struct CachedVehicleChargeSnapshot: Codable {
    let snapshot: VehicleChargeSnapshot?
    let fetchedAt: Date
}

struct ElectricityMapsData: Codable {
    let carbonIntensity: Int
    let fossilFuelPercentage: Double

    enum CodingKeys: String, CodingKey {
        case carbonIntensity = "carbonIntensity"
        case fossilFuelPercentage = "fossilFuelPercentage"
    }
}

struct WallConnectorVitals: Codable {
    let contactorClosed: Bool
    let vehicleConnected: Bool
    let session: Int
    let gridVolts: Double
    let gridHertz: Double
    let vehicleCurrentAmps: Double
    let uptime: Int
    let evseState: Int

    enum CodingKeys: String, CodingKey {
        case contactorClosed = "contactor_closed"
        case vehicleConnected = "vehicle_connected"
        case session = "session_s"
        case gridVolts = "grid_v"
        case gridHertz = "grid_hz"
        case vehicleCurrentAmps = "vehicle_current_a"
        case uptime = "uptime_s"
        case evseState = "evse_state"
    }
}

extension WallConnectorVitals {
    // Approximate instantaneous charging power (W).
    // Uses `grid_v * vehicle_current_a` which is a decent single-phase estimate.
    var wallConnectorPower: Double { gridVolts * vehicleCurrentAmps }

    var fleetWallConnectorState: Double? {
        if contactorClosed && vehicleCurrentAmps > 0 {
            return 1.0
        }
        if vehicleConnected {
            return 4.0
        }
        return nil
    }
}

#if os(macOS) || os(iOS)
private final class AuthPresentationContextProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
#if os(macOS)
        return NSApplication.shared.windows.first ?? ASPresentationAnchor()
#else
        let windowScenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }

        for scene in windowScenes {
            if let keyWindow = scene.windows.first(where: \.isKeyWindow) {
                return keyWindow
            }
            if let firstWindow = scene.windows.first {
                return firstWindow
            }
        }
        return ASPresentationAnchor()
#endif
    }
}
#endif
