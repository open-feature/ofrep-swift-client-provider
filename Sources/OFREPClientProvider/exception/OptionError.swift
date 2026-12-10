import Foundation

public enum InvalidOptions: Error, Equatable {
    case invalidEndpoint(message: String)
}
