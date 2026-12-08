import Foundation
import WorkinOnItCore

enum AnimationBridgeScript {
    static let receiverProperty = "__workinOnItReceive"
    static let themeStateReceiverProperty = "__workinOnItReceiveThemeState"
    static let themeStateMessageName = "workinOnItThemeState"

    /// Encodes any UTF-8 string into a safe JS string literal (immune to U+2028/U+2029 and </script>).
    static func jsStringLiteral(_ value: String) -> String {
        let encoded = (try? JSONEncoder().encode(value))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        return encoded
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
            .replacingOccurrences(of: "</", with: "<\\/")
    }

    static func bootstrapSource(
        hostVersion: String,
        screen: DisplayGeometry,
        displays: DisplayTopology,
        preferences: ThemePreferences = .default,
        initialPayload: EncodedStatusPayload,
        bridgeToken: String,
        initialThemeStateJSON: String? = nil
    ) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let screenJSON = (try? encoder.encode(screen))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let displaysJSON = (try? encoder.encode(displays))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let preferencesJSON = (try? encoder.encode(preferences))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let themeStateLiteral = initialThemeStateJSON.map(jsStringLiteral) ?? "null"

        return """
        (() => {
          "use strict";
          if (Object.prototype.hasOwnProperty.call(window, "workinOnIt")) return;

          const TOKEN = \(jsStringLiteral(bridgeToken));
          const HOST_VERSION = \(jsStringLiteral(hostVersion));
          const EVENT_NAME = "workinonit:status";
          const THEME_STATE_EVENT = "workinonit:themestate";
          const THEME_STATE_HANDLER = \(jsStringLiteral(themeStateMessageName));

          function deepFreeze(value) {
            if (value === null || typeof value !== "object") return value;
            if (Object.isFrozen(value)) return value;
            const keys = Object.getOwnPropertyNames(value);
            for (let i = 0; i < keys.length; i++) {
              deepFreeze(value[keys[i]]);
            }
            return Object.freeze(value);
          }

          function parseFrozen(jsonText) {
            return deepFreeze(JSON.parse(jsonText));
          }

          const screenInfo = parseFrozen(\(jsStringLiteral(screenJSON)));
          const displaysInfo = parseFrozen(\(jsStringLiteral(displaysJSON)));
          const preferencesInfo = parseFrozen(\(jsStringLiteral(preferencesJSON)));
          let currentStatus = parseFrozen(\(jsStringLiteral(initialPayload.jsonString)));
          let lastRevision = typeof currentStatus.revision === "number" ? currentStatus.revision : -1;
          const listeners = new Set();

          const initialThemeStateRaw = \(themeStateLiteral);
          let currentThemeState = null;
          if (typeof initialThemeStateRaw === "string" && initialThemeStateRaw.length > 0) {
            try { currentThemeState = parseFrozen(initialThemeStateRaw); } catch (_) {}
          }
          const themeStateListeners = new Set();

          function notifyAll(snapshot) {
            const snapshotListeners = Array.from(listeners);
            for (let i = 0; i < snapshotListeners.length; i++) {
              try {
                snapshotListeners[i](snapshot);
              } catch (_) {}
            }
            try {
              window.dispatchEvent(new CustomEvent(EVENT_NAME, { detail: snapshot }));
            } catch (_) {}
          }

          function notifyThemeState(state) {
            const snapshotListeners = Array.from(themeStateListeners);
            for (let i = 0; i < snapshotListeners.length; i++) {
              try {
                snapshotListeners[i](state);
              } catch (_) {}
            }
            try {
              window.dispatchEvent(new CustomEvent(THEME_STATE_EVENT, { detail: state }));
            } catch (_) {}
          }

          const receive = Object.freeze(function(token, jsonText) {
            if (token !== TOKEN || typeof jsonText !== "string") return false;
            const next = parseFrozen(jsonText);
            const rev = typeof next.revision === "number" ? next.revision : -1;
            if (rev >= 0 && rev <= lastRevision) return false;
            lastRevision = rev;
            currentStatus = next;
            notifyAll(currentStatus);
            return true;
          });

          const receiveThemeState = Object.freeze(function(token, jsonText) {
            if (token !== TOKEN || typeof jsonText !== "string") return false;
            try {
              currentThemeState = parseFrozen(jsonText);
              notifyThemeState(currentThemeState);
              return true;
            } catch (_) {
              return false;
            }
          });

          Object.defineProperty(window, \(jsStringLiteral(receiverProperty)), {
            value: receive,
            writable: false,
            configurable: false,
            enumerable: false
          });

          Object.defineProperty(window, \(jsStringLiteral(themeStateReceiverProperty)), {
            value: receiveThemeState,
            writable: false,
            configurable: false,
            enumerable: false
          });

          const api = Object.freeze({
            version: 1,
            hostVersion: HOST_VERSION,
            isDevPreview: false,
            screen: screenInfo,
            displays: displaysInfo,
            preferences: preferencesInfo,
            getStatus() {
              return currentStatus;
            },
            subscribe(listener, options) {
              if (typeof listener !== "function") {
                throw new TypeError("workinOnIt.subscribe expects a function");
              }
              listeners.add(listener);
              const immediate = !options || options.immediate !== false;
              if (immediate) {
                try { listener(currentStatus); } catch (_) {}
              }
              let active = true;
              return function unsubscribe() {
                if (!active) return;
                active = false;
                listeners.delete(listener);
              };
            },
            getThemeState() {
              return currentThemeState;
            },
            setThemeState(nextState) {
              if (nextState === null || typeof nextState !== "object") return false;
              let serialized = "";
              try {
                serialized = JSON.stringify(nextState);
                if (serialized.length > 8192) return false;
                currentThemeState = parseFrozen(serialized);
              } catch (_) {
                return false;
              }
              try {
                const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers[THEME_STATE_HANDLER];
                if (handler && typeof handler.postMessage === "function") {
                  handler.postMessage({ token: TOKEN, json: serialized });
                }
              } catch (_) {}
              return true;
            },
            subscribeThemeState(listener, options) {
              if (typeof listener !== "function") {
                throw new TypeError("workinOnIt.subscribeThemeState expects a function");
              }
              themeStateListeners.add(listener);
              const immediate = !options || options.immediate !== false;
              if (immediate && currentThemeState !== null) {
                try { listener(currentThemeState); } catch (_) {}
              }
              let active = true;
              return function unsubscribe() {
                if (!active) return;
                active = false;
                themeStateListeners.delete(listener);
              };
            }
          });

          Object.defineProperty(window, "workinOnIt", {
            value: api,
            writable: false,
            configurable: false,
            enumerable: true
          });
        })();
        """
    }

    static let pushBody = "return window[\"\(receiverProperty)\"]?.(token, json) ?? false;"
    static let pushThemeStateBody = "return window[\"\(themeStateReceiverProperty)\"]?.(token, json) ?? false;"
}
