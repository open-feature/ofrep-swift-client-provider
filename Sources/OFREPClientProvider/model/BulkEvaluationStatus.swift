enum BulkEvaluationStatus {
    case successNoChanges
    case successWithChanges
    case rateLimited
    /// The evaluation context changed while the request was in flight; the result was discarded.
    case outdated
}
