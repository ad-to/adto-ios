/// A customer's gender.
public enum AdtoGender: Sendable {
  case female
  case male
}

/// How a customer signed up or signed in.
public enum AdtoSignInMethod: Sendable {
  /// Email and password.
  case email
  case google
  case apple
  case facebook
  case github
  /// A phone number.
  case phone
  /// A guest or anonymous account.
  case guest
  case other
}

/// The values of one `identify` call.
struct AdtoUser: Sendable, Equatable {
  var customerId: String
  var name: String?
  var email: String?
  var phone: String?
  var gender: AdtoGender?
  var signInMethod: AdtoSignInMethod?
}

// The values the server knows. They are also in files of earlier versions.

extension AdtoGender {
  var wire: String {
    switch self {
    case .female: "f"
    case .male: "m"
    }
  }
}

extension AdtoSignInMethod {
  var wire: String {
    switch self {
    case .email: "email"
    case .google: "google"
    case .apple: "apple"
    case .facebook: "facebook"
    case .github: "github"
    case .phone: "phone"
    case .guest: "guest"
    case .other: "other"
    }
  }
}
