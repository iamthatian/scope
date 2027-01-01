//! Only authenticated manifest fields are passed to these gates.
use serde::{Deserialize, Serialize};
pub const PROTOCOL: u32 = 3;
/// Replicated document-format capabilities for this build (reads historical formats, publishes V3).
pub const FORMAT_CAPABILITY_READER: u32 = 3;
pub const FORMAT_CAPABILITY_WRITER: u32 = 3;

/// Replicated document-format compatibility policy, kept conceptually separate
/// from encryption key epochs (`epoch`, `suite`) and device authorization.
#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct FormatPolicy {
    pub format_epoch: u32,
    pub min_reader: u32,
    pub min_writer: u32,
}

impl FormatPolicy {
    pub fn accepts(self, floor: Option<Self>, write: bool) -> bool {
        (1..=FORMAT_CAPABILITY_READER).contains(&self.format_epoch)
            && self.min_reader >= 1
            && self.min_reader <= FORMAT_CAPABILITY_READER
            && self.min_writer >= self.min_reader
            && (!write || self.min_writer <= FORMAT_CAPABILITY_WRITER)
            && floor.is_none_or(|old| {
                self.format_epoch >= old.format_epoch
                    && self.min_reader >= old.min_reader
                    && self.min_writer >= old.min_writer
            })
    }
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
pub struct Policy {
    pub generation: u64,
    pub epoch: u64,
    pub suite: u8,
    pub reader: u32,
    pub writer: u32,
    pub phase: u8,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub format: Option<FormatPolicy>,
}
impl Policy {
    pub fn accepts(self, floor: Option<Self>, write: bool) -> bool {
        let format_ok = match (self.format, floor.and_then(|old| old.format)) {
            (Some(fmt), old_fmt) => fmt.accepts(old_fmt, write),
            (None, Some(_)) => false, // Never silently downgrade once format policy is active.
            (None, None) => true,
        };
        format_ok
            && self.generation >= self.epoch
            && self.epoch > 0
            && self.suite == super::SUITE
            && self.reader >= 3
            && self.reader <= PROTOCOL
            && self.writer >= self.reader
            && (!write || self.writer <= PROTOCOL)
            && self.phase <= 2
            && floor.is_none_or(|old| {
                self == old
                    || (self.generation > old.generation
                        && self.epoch >= old.epoch
                        && self.reader >= old.reader
                        && self.writer >= old.writer
                        && self.phase >= old.phase)
            })
    }
}
pub fn check(current: &str, previous: &str, write: bool) -> bool {
    let Ok(policy) = serde_json::from_str::<Policy>(current) else {
        return false;
    };
    let floor = if previous.is_empty() {
        None
    } else {
        let Ok(old) = serde_json::from_str(previous) else {
            return false;
        };
        Some(old)
    };
    policy.accepts(floor, write)
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn fences() {
        let old = Policy {
            generation: 2,
            epoch: 2,
            suite: 1,
            reader: 3,
            writer: 3,
            phase: 1,
            format: None,
        };
        for new in [
            Policy {
                generation: 1,
                ..old
            },
            Policy { epoch: 1, ..old },
            Policy {
                phase: 0,
                generation: 3,
                ..old
            },
            Policy { suite: 2, ..old },
            Policy {
                writer: 4,
                generation: 3,
                ..old
            },
        ] {
            assert!(!new.accepts(Some(old), true));
        }
        assert!(Policy {
            writer: 4,
            generation: 3,
            ..old
        }
        .accepts(Some(old), false));
        assert!(Policy {
            generation: 3,
            epoch: 3,
            ..old
        }
        .accepts(Some(old), true));
        assert!(!check("{}", "", true));
    }

    #[test]
    fn format_epoch_expand_fence_and_contract_gates() {
        let base = Policy {
            generation: 1,
            epoch: 1,
            suite: 1,
            reader: 3,
            writer: 3,
            phase: 1,
            format: Some(FormatPolicy {
                format_epoch: 2,
                min_reader: 1,
                min_writer: 1,
            }),
        };
        assert!(base.accepts(None, true));

        // Fence: V2 client can read and write; older V1 writers would be fenced.
        let fenced = Policy {
            generation: 2,
            format: Some(FormatPolicy {
                format_epoch: 2,
                min_reader: 1,
                min_writer: 2,
            }),
            ..base
        };
        assert!(fenced.accepts(Some(base), true));

        let production = Policy {
            generation: 3,
            format: Some(FormatPolicy {
                format_epoch: 3,
                min_reader: 3,
                min_writer: 3,
            }),
            ..fenced
        };
        assert!(production.accepts(Some(fenced), true));
        assert!(production.accepts(Some(production), false));
        assert!(!Policy {
            generation: 4,
            ..fenced
        }
        .accepts(Some(production), true));
        for (epoch, reader, writer, readable) in
            [(3, 3, 4, true), (4, 3, 3, false), (4, 4, 4, false)]
        {
            let future = Policy {
                generation: 4,
                format: Some(FormatPolicy {
                    format_epoch: epoch,
                    min_reader: reader,
                    min_writer: writer,
                }),
                ..production
            };
            assert_eq!(future.accepts(Some(production), false), readable);
            assert!(!future.accepts(Some(production), true));
        }

        // Downgrading format_epoch or dropping format policy is rejected.
        let downgraded = Policy {
            generation: 3,
            format: Some(FormatPolicy {
                format_epoch: 1,
                min_reader: 1,
                min_writer: 1,
            }),
            ..fenced
        };
        assert!(!downgraded.accepts(Some(fenced), true));
        let stripped = Policy {
            generation: 3,
            format: None,
            ..fenced
        };
        assert!(!stripped.accepts(Some(fenced), true));
    }
}

/// Plan a single owner mutation before signing or emitting any network I/O.
/// Phase 0 imports legacy records, 1 has verified secure history, 2 is closed.
/// A membership removal always starts a fresh key generation.
pub fn advance(
    current: &str,
    rotate: bool,
    removed: bool,
    verified: bool,
    close: bool,
) -> Option<String> {
    let mut next = serde_json::from_str::<Policy>(current).ok()?;
    if !next.accepts(None, true)
        || (removed && !rotate)
        || (rotate && (verified || close))
        || (close && (verified || next.phase != 1))
    {
        return None;
    }
    next.generation = next.generation.checked_add(1)?;
    if rotate {
        next.epoch = next.epoch.checked_add(1)?;
    }
    if verified {
        next.phase = next.phase.max(1);
    }
    if close {
        next.phase = 2;
    }
    serde_json::to_string(&next).ok()
}
#[cfg(test)]
mod migrations {
    use super::*;
    #[test]
    fn enforce_owner_transitions() {
        let p = serde_json::to_string(&Policy {
            generation: 1,
            epoch: 1,
            reader: 3,
            writer: 3,
            phase: 0,
            suite: 1,
            format: None,
        })
        .unwrap();
        assert!(advance(&p, false, true, false, false).is_none());
        assert!(advance(&p, false, false, false, true).is_none());
        let rotate = advance(&p, true, true, false, false).unwrap();
        let verified = advance(&rotate, false, false, true, false).unwrap();
        let closed = advance(&verified, false, false, false, true).unwrap();
        assert!(check(&closed, &p, true));
        assert!(!check(&verified, &closed, true));
        assert!(advance(&closed, false, false, false, true).is_none());
        assert_eq!(serde_json::from_str::<Policy>(&closed).unwrap().epoch, 2);
    }
}
