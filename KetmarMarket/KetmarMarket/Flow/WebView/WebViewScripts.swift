import Foundation

enum WebViewScripts: String {
    case interceptGeolocation
    case observeFetch
    case fetchLocalStorageAuthToken

    var script: String {
        switch self {
        case .interceptGeolocation:
            """
            (function() {
                var callbacks = {};
                var callbackId = 0;

                window.didUpdateLocation = function(position) {
                    var id = position.callbackId;
                    if (callbacks[id]) {
                        callbacks[id].success(position);
                        delete callbacks[id];
                    }
                };

                window.didFailLocation = function(error) {
                    var id = error.callbackId;
                    if (callbacks[id]) {
                        callbacks[id].error(error);
                        delete callbacks[id];
                    }
                };

                navigator.geolocation.getCurrentPosition = function(success, error, options) {
                    var id = callbackId++;
                    callbacks[id] = { success: success, error: error };
                    window.webkit.messageHandlers.\(WebViewScripts.interceptGeolocation.rawValue).postMessage({
                        type: 'getCurrentPosition',
                        callbackId: id,
                        options: options
                    });
                };
            })();
            """

        case .observeFetch:
            """
            (function() {
                var originalFetch = window.fetch;
                window.fetch = function() {
                    var url = arguments[0];
                    window.webkit.messageHandlers.\(WebViewScripts.observeFetch.rawValue).postMessage({url: url});
                    return originalFetch.apply(this, arguments);
                };
            })();
            """

        case .fetchLocalStorageAuthToken:
            """
            (function() {
                return localStorage.getItem('ketmar_auth_token');
            })();
            """
        }
    }
}
