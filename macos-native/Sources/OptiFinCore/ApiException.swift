import Foundation

package enum ApiErrorKind: String, Sendable {
    case unreachable, timeout, certificate, unauthorized, forbidden, server
    case notJellyfin, unsupportedVersion, quickConnectDisabled, playbackDenied, unexpected
}

package struct ApiException: Error, Sendable {
    package var kind: ApiErrorKind
    package var detail: String?
    package var status: Int?

    package init(_ kind: ApiErrorKind, _ detail: String? = nil, status: Int? = nil) {
        self.kind = kind
        self.detail = detail
        self.status = status
    }

    package var userMessage: String {
        switch kind {
        case .unreachable: return L.t("Serveur injoignable. Vérifiez l’adresse et votre connexion.")
        case .timeout: return L.t("Le serveur met trop de temps à répondre.")
        case .certificate: return L.t("Certificat HTTPS invalide pour ce serveur.")
        case .unauthorized: return L.t("Identifiant ou mot de passe incorrect.")
        case .forbidden: return L.t("Accès refusé par le serveur.")
        case .server: return L.f("Erreur du serveur ({0}). Réessayez plus tard.", status ?? 0)
        case .notJellyfin: return L.t("Cette adresse ne correspond pas à un serveur Jellyfin.")
        case .unsupportedVersion: return L.f("Jellyfin {0} n’est pas pris en charge (10.9 minimum).", detail ?? "?")
        case .quickConnectDisabled: return L.t("Quick Connect est désactivé sur ce serveur.")
        case .playbackDenied:
            switch detail {
            case "NotAllowed": return L.t("La lecture de ce contenu n’est pas autorisée pour votre compte.")
            case "NoCompatibleStream": return L.t("Aucun flux compatible : le serveur ne peut pas préparer ce fichier.")
            case "RateLimitExceeded": return L.t("Limite de débit du serveur atteinte. Réessayez plus tard.")
            default: return L.f("Le serveur a refusé la lecture ({0}).", detail ?? "")
            }
        case .unexpected: return L.t("Une erreur inattendue est survenue.")
        }
    }

    package static func from(_ error: Error) -> ApiException {
        if let api = error as? ApiException { return api }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorTimedOut: return ApiException(.timeout)
            case NSURLErrorServerCertificateUntrusted, NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate,
                 NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorClientCertificateRejected:
                return ApiException(.certificate)
            case NSURLErrorCancelled:
                return ApiException(.unexpected, "cancelled")
            case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet,
                 NSURLErrorDNSLookupFailed:
                return ApiException(.unreachable, ns.localizedDescription)
            default: return ApiException(.unreachable, ns.localizedDescription)
            }
        }
        if error is DecodingError { return ApiException(.unexpected, String(describing: error)) }
        return ApiException(.unexpected, error.localizedDescription)
    }
}
