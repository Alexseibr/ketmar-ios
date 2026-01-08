import SnapKit
import UIKit
import WebKit
import CoreLocation
import AVFoundation

class WebViewViewController: UIViewController {
    
    private let viewModel: WebViewViewModel
    private let locationManager: LocationManager

    private weak var delegate: WebViewViewControllerDelegate?

    private lazy var webView: WKWebView = {
        let contentController = WKUserContentController()

        // Geolocation Interceptor Script
        let geolocationScript = WKUserScript(
            source: WebViewScripts.interceptGeolocation.script,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        contentController.addUserScript(geolocationScript)
        contentController.add(self, name: WebViewScripts.interceptGeolocation.rawValue)

        // Fetch Observer Script
        let fetchScript = WKUserScript(
            source: WebViewScripts.observeFetch.script,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        contentController.addUserScript(fetchScript)
        contentController.add(self, name: WebViewScripts.observeFetch.rawValue)

        let config = WKWebViewConfiguration()
        config.userContentController = contentController
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let wv = WKWebView(frame: .zero, configuration: config)
        return wv
    }()

    init(
        viewModel: WebViewViewModel,
        locationManager: LocationManager,
        delegate: WebViewViewControllerDelegate?
    ) {
        self.viewModel = viewModel
        self.locationManager = locationManager

        self.delegate = delegate

        super.init(nibName: nil, bundle: nil)
    }
    
    @available(*, unavailable) required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func loadURL(_ url: URL) {
        let request = URLRequest(url: url)
        webView.load(request)
    }

    deinit {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: WebViewScripts.interceptGeolocation.rawValue)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: WebViewScripts.observeFetch.rawValue)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupView()
        setupConstraints()
        setupLocationManager()
        
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        loadBaseURL()
    }
    
    private func setupLocationManager() {
        locationManager.requestLocationPermission()
    }
    
    private func requestCameraPermission(completion: @escaping (Bool) -> Void) {
        let cameraAuthStatus = AVCaptureDevice.authorizationStatus(for: .video)
        
        switch cameraAuthStatus {
        case .authorized:
            completion(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    completion(granted)
                }
            }
        case .denied, .restricted:
            completion(false)
        @unknown default:
            completion(false)
        }
    }

    private func setupView() {
        view.backgroundColor = .white
        view.addSubview(webView)
    }

    private func setupConstraints() {
        webView.snp.makeConstraints { make in
            make.edges.equalTo(view.safeAreaLayoutGuide)
        }
    }

    private func loadBaseURL() {
        guard let url = viewModel.baseURL else {
            print("Failed to load base URL")
            return
        }

        let request = URLRequest(url: url)
        webView.load(request)
    }
}

extension WebViewViewController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        fetchLocalStorageData { [weak self] authToken in
            self?.viewModel.handleAuthToken(authToken)
        }
    }
}

// MARK: - WKScriptMessageHandler

extension WebViewViewController: WKScriptMessageHandler {

    enum ObservableURL: String {
        case smsLogin = "/api/auth/sms/login"
    }
    
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        switch message.name {
        case WebViewScripts.interceptGeolocation.rawValue:
            handleGeolocationMessage(message)

        case WebViewScripts.observeFetch.rawValue:
            handleFetchMessage(message)

        default:
            break
        }
    }
    
    private func handleFetchMessage(_ message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let urlString = body["url"] as? String
        else { return }

        // В будущем это будет как canHandle() -> Bool
        guard urlString.contains(ObservableURL.smsLogin.rawValue) else { return }
        fetchLocalStorageData { [weak self] authToken in
            self?.viewModel.handleAuthToken(authToken)
        }
    }

    private func handleGeolocationMessage(_ message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let type = body["type"] as? String,
              type == "getCurrentPosition",
              let callbackId = body["callbackId"] as? Int
        else { return }
        
        handleGetCurrentPosition(callbackId: callbackId)
    }
    
    private func handleGetCurrentPosition(callbackId: Int) {
        guard locationManager.isAuthorized else {
            injectLocationError(callbackId: callbackId, code: 1, message: "Location permission denied")
            return
        }
        
        if let location = locationManager.currentLocation {
            injectLocation(location, callbackId: callbackId)
        } else {
            locationManager.requestLocation()
            
            // Wait a bit for location update
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self = self else { return }
                if let location = self.locationManager.currentLocation {
                    self.injectLocation(location, callbackId: callbackId)
                } else {
                    self.injectLocationError(callbackId: callbackId, code: 2, message: "Position unavailable")
                }
            }
        }
    }
    
    private func injectLocation(_ location: CLLocation, callbackId: Int) {
        let timestamp = location.timestamp.timeIntervalSince1970 * 1000 // Convert to milliseconds
        
        let positionDict: [String: Any] = [
            "coords": [
                "latitude": location.coordinate.latitude,
                "longitude": location.coordinate.longitude,
                "altitude": location.altitude,
                "accuracy": location.horizontalAccuracy,
                "altitudeAccuracy": location.verticalAccuracy
            ],
            "timestamp": timestamp,
            "callbackId": callbackId
        ]
        
        guard let jsonData = try? JSONSerialization.data(withJSONObject: positionDict),
              let jsonString = String(data: jsonData, encoding: .utf8) else { return }
        
        webView.evaluateJavaScript("didUpdateLocation(\(jsonString))")
    }
    
    private func injectLocationError(callbackId: Int, code: Int, message: String) {
        let errorDict: [String: Any] = [
            "code": code,
            "message": message,
            "callbackId": callbackId
        ]
        
        guard let jsonData = try? JSONSerialization.data(withJSONObject: errorDict),
              let jsonString = String(data: jsonData, encoding: .utf8) else { return }
        
        webView.evaluateJavaScript("didFailLocation(\(jsonString))")
    }
}

// MARK: - WKUIDelegate

extension WebViewViewController: WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        requestGeolocationPermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        // Deny the web permission request since we're handling it natively
        decisionHandler(.deny)
    }
    
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        // Запрашиваем разрешение у системы
        switch type {
        case .camera:
            requestCameraPermission { granted in
                decisionHandler(granted ? .grant : .deny)
            }
        @unknown default:
            decisionHandler(.deny)
        }
    }
}

// MARK: - Helpers

extension WebViewViewController {
    func fetchLocalStorageData(completion: @escaping (String?) -> Void) {
        webView.evaluateJavaScript(
            WebViewScripts.fetchLocalStorageAuthToken.script
        ) { (result, error) in
            completion(result as? String)
        }
    }
}
