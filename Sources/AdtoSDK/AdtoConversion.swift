/// The store a purchase was made in.
public enum AdtoStore: Sendable {
  case appStore
  case play
}

/// What was bought.
public enum AdtoPurchaseType: Sendable {
  case oneTime
  case subscription
}

/// What happened to a transaction.
public enum AdtoTransactionType: Sendable {
  case purchase
  /// Takes its revenue off the link's revenue.
  case refund
  /// A subscription that will not renew. Counts nothing.
  case cancel
}

/// The values of one `trackConversion` call.
struct AdtoConversion: Sendable, Equatable {
  var revenue: Double
  var currency: String?
  var eventName: String?
  var productId: String?
  var transactionId: String?
  var originalTransactionId: String?
  var store: AdtoStore?
  var purchaseType: AdtoPurchaseType?
  var quantity: Int?
  var appStoreJWS: String?
  var transactionType: AdtoTransactionType
  var metadata: [String: AdtoValue]
}

// The values the server knows.

extension AdtoStore {
  var wire: String {
    switch self {
    case .appStore: "app_store"
    case .play: "play"
    }
  }
}

extension AdtoPurchaseType {
  var wire: String {
    switch self {
    case .oneTime: "one_time"
    case .subscription: "subscription"
    }
  }
}

extension AdtoTransactionType {
  var wire: String {
    switch self {
    case .purchase: "purchase"
    case .refund: "refund"
    case .cancel: "cancel"
    }
  }
}
