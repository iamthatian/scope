//! Errors crossing the model, persistence and native boundaries. Preserve the
//! human-readable descriptions used by existing CLI and JSON clients.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[cfg(feature = "csv-import")]
    #[error(transparent)]
    Csv(#[from] csv::Error),
    #[cfg(feature = "dates")]
    #[error(transparent)]
    Local(#[from] haru_calendar::LocalError),
    #[cfg(feature = "dates")]
    #[error(transparent)]
    Zone(#[from] chrono_tz::ParseError),
    #[cfg(feature = "dates")]
    #[error(transparent)]
    Date(#[from] chrono::ParseError),
    #[error("Missing {0}")]
    Missing(String),
    #[error("{0}")]
    Invalid(String),
    #[error("Tasks can be nested up to six levels deep.")]
    TaskDepth { limit: usize },
    #[error("{0}")]
    Conflict(&'static str),
    #[error("{0}")]
    Denied(&'static str),
    #[error(transparent)]
    Json(#[from] serde_json::Error),
    #[error(transparent)]
    Io(#[from] std::io::Error),
    #[error(transparent)]
    Number(#[from] std::num::ParseIntError),
    #[error(transparent)]
    Bounds(#[from] std::num::TryFromIntError),
    #[error(transparent)]
    Utf8(#[from] std::str::Utf8Error),
    #[error(transparent)]
    Encoding(#[from] std::string::FromUtf8Error),
    #[cfg(feature = "database")]
    #[error(transparent)]
    Database(#[from] rusqlite::Error),
    #[error(transparent)]
    Id(#[from] uuid::Error),
    #[error(transparent)]
    Format(#[from] std::fmt::Error),
    #[error(transparent)]
    Environment(#[from] std::env::VarError),
    #[error("{0}")]
    Replica(#[source] Box<dyn std::error::Error>),
    #[error("{0}")]
    Import(#[source] Box<dyn std::error::Error>),
    #[error("{0}")]
    Service(#[from] Box<dyn std::error::Error>),
}

impl From<&str> for Error {
    fn from(message: &str) -> Self {
        Self::Invalid(message.into())
    }
}
impl From<String> for Error {
    fn from(message: String) -> Self {
        Self::Invalid(message)
    }
}

impl Error {
    pub fn replica(source: impl std::error::Error + 'static) -> Self {
        Self::Replica(Box::new(source))
    }
    pub fn import(source: impl std::error::Error + 'static) -> Self {
        Self::Import(Box::new(source))
    }
}
