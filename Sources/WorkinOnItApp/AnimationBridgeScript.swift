import Foundation
import WorkinOnItCore

enum AnimationBridgeScript {
    static let receiverProperty = "__workinOnItReceive"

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
        bridgeToken: String
    ) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let screenJSON = (try? encoder.encode(screen))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let displaysJSON = (try? encoder.encode(displays))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let preferencesJSON = (try? encoder.encode(preferences))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"

        return """
        (() => {
          "use strict";
          if (Object.prototype.hasOwnProperty.call(window, "workinOnIt")) return;

          const TOKEN = \(jsStringLiteral(bridgeToken));
          const HOST_VERSION = \(jsStringLiteral(hostVersion));
          const EVENT_NAME = "workinonit:status";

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

          Object.defineProperty(window, \(jsStringLiteral(receiverProperty)), {
            value: receive,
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
}
