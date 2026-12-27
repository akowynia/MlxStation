import Foundation

public enum DaemonConnectionError: Error, LocalizedError, Sendable, Equatable {
    case daemonNotRunning(host: String)
    case httpError(statusCode: Int, message: String)
    case decodingError(message: String)
    case streamInterrupted
    case serverError(message: String)
    case invalidURL(String)
    case modelNotFound(String)
    case operationCancelled

    public var errorDescription: String? {
        switch self {
        case .daemonNotRunning(let host):
            return "Błąd: Demon MLX-Station nie jest uruchomiony na \(host). Uruchom aplikację lub wpisz 'mlx-station start'."
        case .httpError(let code, let msg):
            return "Błąd HTTP (\(code)): \(msg)"
        case .decodingError(let msg):
            return "Błąd dekodowania odpowiedzi serwera: \(msg)"
        case .streamInterrupted:
            return "Strumień odpowiedzi został przerwany."
        case .serverError(let msg):
            return "Błąd serwera: \(msg)"
        case .invalidURL(let str):
            return "Niepoprawny adres URL: \(str)"
        case .modelNotFound(let name):
            return "Model '\(name)' nie został odnaleziony."
        case .operationCancelled:
            return "Operacja została przerwana przez użytkownika."
        }
    }
}
