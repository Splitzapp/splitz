//! Moving a bill between devices through a relay that holds only ciphertext.

use std::collections::{BTreeSet, HashMap, HashSet};
use std::sync::Mutex;
use std::time::{Duration, SystemTime};

use serde_json::Value;
use splitz_core::{code, parse_sealed_frame, sealed_size_refusal, sha256_hex, SetAside};

use crate::error::{HostError, Result, SyncFailure};
use crate::keys::SplitsKeys;
use crate::relay::channel_for_bill;
use crate::sealing::Sealing;
use crate::store::BillStore;
use crate::wallet::SplitsRelay;

/// What one sync produced.
#[derive(Debug, Clone)]
pub struct SyncResult {
    /// The merged log, in the order §10.2 puts it.
    pub entries: Vec<Value>,
    /// What the merge refused at ingress (§10.1).
    pub refused: Vec<SetAside>,
    /// Blobs in the channel that would not open under this bill's key.
    ///
    /// Counted rather than ignored. A channel where every blob is unopenable
    /// is a key that is wrong, and that looks identical to a quiet relay
    /// unless somebody is counting.
    ///
    /// Not counted here: a blob in a later frame format, which is `too_new`.
    pub unopenable: usize,
    /// Blobs in the channel written in a frame format later than this build
    /// reads (§11.3, `sealed_future_version`): somebody on the bill runs a
    /// newer app, and this one needs an update to see what they wrote.
    pub too_new: usize,
    /// Every blob this pull read that opened: what
    /// [`SplitsSync::push_except`] need not send again, since this device
    /// seals nothing it cannot open. With [`SyncCursors`],
    /// only what arrived since the previous pull, the earlier blobs being
    /// known to the cursors.
    pub channel: BTreeSet<String>,
}

/// What this device has read of each bill's channel, so that a pull reads
/// only what arrived since the previous one ([`SplitsSync::pull`]).
///
/// A channel only grows, or is dropped whole, so an index names the same blob
/// on every read (§15.5). Kept by the caller for as long as it uses one relay,
/// and given to every [`SplitsSync`] it makes; nothing of it is stored, so a
/// new one reads every channel whole once.
pub struct SyncCursors {
    clock: Box<dyn Fn() -> SystemTime + Send + Sync>,
    held: Mutex<HashMap<String, Cursor>>,
}

impl SyncCursors {
    /// How long a channel is read from its last blob before it is read whole
    /// again.
    pub const WHOLE_READ_EVERY: Duration = Duration::from_secs(24 * 3600);

    pub fn new() -> Self {
        Self::with_clock(SystemTime::now)
    }

    pub fn with_clock(clock: impl Fn() -> SystemTime + Send + Sync + 'static) -> Self {
        Self {
            clock: Box::new(clock),
            held: Mutex::new(HashMap::new()),
        }
    }

    /// How many of `bill_id`'s blobs have been read, or `None` before the
    /// first pull.
    pub fn count_of(&self, bill_id: &str) -> Option<u64> {
        self.lock().get(bill_id).map(|c| c.count)
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<String, Cursor>> {
        self.held.lock().unwrap_or_else(|p| p.into_inner())
    }
}

impl Default for SyncCursors {
    fn default() -> Self {
        Self::new()
    }
}

/// One bill's channel as far as it has been read: the bill key it was read
/// under, when it was last read whole, how many blobs, the first and the last
/// of them, the SHA-256 of each, and the counts and refusals a pull of the
/// whole channel would report.
#[derive(Clone)]
struct Cursor {
    key: String,
    whole_at: SystemTime,
    count: u64,
    first: Option<String>,
    last: Option<String>,
    seen: HashSet<String>,
    unopenable: usize,
    too_new: usize,
    refused: Vec<SetAside>,
}

fn digest(blob: &str) -> String {
    sha256_hex(blob.as_bytes())
}

/// The seconds between one sync of every held bill and the next (§15.5).
///
/// One interval for every bill, whatever is on screen, and a write waits for
/// the next tick: a relay sees when a channel is read and written, and a
/// client that polls only the open bill, or pushes the moment something is
/// typed, tells it which bill is being looked at and when.
pub const RELAY_SYNC_SECONDS: u32 = 30;

/// Syncs one bill through a relay.
///
/// Everything promised about the relay lives here: entries are sealed under
/// the bill key before they leave, the channel is the bill id's hash so the
/// relay cannot name the bill, and merging is the same order-independent set
/// union the local store already performs — so a device that has been offline
/// merges what it missed rather than reconciling two versions of a summary.
pub struct SplitsSync<'a> {
    store: &'a BillStore<'a>,
    keys: &'a SplitsKeys<'a>,
    relay: &'a dyn SplitsRelay,
    cursors: Option<&'a SyncCursors>,
}

impl<'a> SplitsSync<'a> {
    pub fn new(
        store: &'a BillStore<'a>,
        keys: &'a SplitsKeys<'a>,
        relay: &'a dyn SplitsRelay,
    ) -> Self {
        Self {
            store,
            keys,
            relay,
            cursors: None,
        }
    }

    /// This sync, reading each channel from where `cursors` last read it.
    pub fn with_cursors(mut self, cursors: &'a SyncCursors) -> Self {
        self.cursors = Some(cursors);
        self
    }

    /// Pulls what this device does not hold, then pushes what the channel
    /// does not.
    ///
    /// Pull first, so a push the relay refuses — a store that is full, a log
    /// that has outgrown what one request carries — never stops this device
    /// seeing what the others wrote. The push then sends only blobs the fetch
    /// did not return: sealing is deterministic, so a blob the channel holds
    /// is an entry it holds. Both directions merge by content, so running this
    /// twice, or on two devices at once, converges.
    pub fn sync(&self, bill_id: &str) -> Result<SyncResult> {
        let result = self.pull(bill_id)?;
        self.push_except(bill_id, &result.channel)?;
        Ok(result)
    }

    /// Seals every entry this device holds, as it holds it, and pushes it to
    /// the bill's channel.
    ///
    /// **Nothing is signed here.** An entry is signed by the device that
    /// writes it, when it writes it. The store also holds what peers pushed,
    /// and an unsigned entry a peer wrote in this device's name would
    /// otherwise be signed with this device's key on the next push — a forged
    /// confirmation becoming a genuine one. A blob is keyed by its content, so
    /// pushing the whole log every time is safe: the relay stores each entry
    /// once however often it is sent.
    pub fn push(&self, bill_id: &str) -> Result<Vec<Value>> {
        self.push_except(bill_id, &BTreeSet::new())
    }

    /// [`Self::push`], leaving out the blobs in `held` — what the channel is
    /// known to hold, as a [`SyncResult::channel`] gives it — and the blobs
    /// the [`SyncCursors`] saw in the channel.
    pub fn push_except(&self, bill_id: &str, held: &BTreeSet<String>) -> Result<Vec<Value>> {
        let entries = self.store.read(bill_id)?;
        if entries.is_empty() {
            return Ok(entries);
        }
        let key = self.require_key(bill_id)?;
        refuse_foreign_key(self.keys, bill_id, &key, &entries)?;
        // An entry no bucket holds is not pushed, and the rest still are: this
        // device never writes one (`sign_entry` refuses it), but a peer's can
        // arrive through an older frame, and one entry must not hold back
        // every other this device has to send.
        let mut blobs = Vec::with_capacity(entries.len());
        for entry in &entries {
            if matches!(sealed_size_refusal(entry), Ok(Some(_))) {
                continue;
            }
            blobs.push(Sealing.seal(entry, &key)?);
        }
        let held_by_cursor = self.cursors.map(|c| c.lock());
        let seen = held_by_cursor
            .as_ref()
            .and_then(|m| m.get(bill_id))
            .filter(|c| c.key == key)
            .map(|c| &c.seen);
        let fresh: Vec<String> = blobs
            .into_iter()
            .filter(|b| {
                !held.contains(b) && seen.is_none_or(|s| s.is_empty() || !s.contains(&digest(b)))
            })
            .collect();
        drop(held_by_cursor);
        if !fresh.is_empty() {
            self.relay.push(&channel_for_bill(bill_id), &fresh)?;
        }
        Ok(entries)
    }

    /// Fetches the channel, opens what it can, and merges it into what is
    /// held.
    ///
    /// Everything that opens is merged. Authorship is **not** judged here: an
    /// entry admitted or refused by what this device happened to hold when it
    /// arrived would make the stored log depend on network order, and two
    /// devices that pulled the same entries in a different order would then
    /// hold different bills. §10.7 decides authorship over the whole log at
    /// fold time, where the answer is the same on every device and a locally
    /// written entry faces exactly the rules a synced one does.
    ///
    /// A pull alone carries no work and sends nothing, so a host can pull every
    /// bill before it pushes any: a slow push then never holds back what the
    /// others wrote.
    ///
    /// With [`SyncCursors`], a pull after the first fetches the channel from
    /// the last blob the previous one read, and opens only what follows it.
    /// That blob coming back first is what says the channel is the one read
    /// before: otherwise (the channel was dropped and begun again), whenever
    /// the bill's key changed or nothing of it is held here, and once
    /// [`SyncCursors::WHOLE_READ_EVERY`] has passed since the channel was last
    /// read whole, the channel is read whole. The last bounds how long a
    /// channel dropped and begun again with that same blob at that same index
    /// goes unnoticed, which leaves what this device holds unpushed.
    pub fn pull(&self, bill_id: &str) -> Result<SyncResult> {
        let key = self.require_key(bill_id)?;
        let channel = channel_for_bill(bill_id);
        let now = self.cursors.map(|c| (c.clock)());
        let mut base = self.cursors.and_then(|c| c.lock().get(bill_id).cloned());
        if let (Some(b), Some(now)) = (&base, now) {
            let due = now
                .duration_since(b.whole_at)
                .is_ok_and(|d| d >= SyncCursors::WHOLE_READ_EVERY);
            if b.key != key || due || self.store.read(bill_id)?.is_empty() {
                base = None;
            }
        }
        let mut read = Reading::new(&key);
        let mut whole = base.is_none();
        if let Some(known) = base.clone() {
            let from = known.count.saturating_sub(1);
            let mut first = known.count > 0;
            self.relay.fetch_pages(&channel, from, &mut |page| {
                let mut skip = 0;
                if std::mem::take(&mut first) {
                    if !page.is_empty() && page.first() == known.last.as_ref() {
                        skip = 1;
                    } else if !page.is_empty() && page.first() == known.first.as_ref() {
                        // A relay that ignores `from` answers the whole channel (§15.5).
                        let n = known.count as usize;
                        if page.len() >= n && Some(&page[n - 1]) == known.last.as_ref() {
                            skip = n;
                        } else {
                            base = None;
                        }
                    } else {
                        whole = true;
                        return Ok(false);
                    }
                }
                read.add(&page[skip..]);
                Ok(true)
            })?;
        }
        if whole {
            base = None;
            self.relay.fetch_pages(&channel, 0, &mut |page| {
                read.add(&page);
                Ok(true)
            })?;
        }
        let Reading {
            entries,
            opened,
            count,
            unopenable,
            too_new,
            first,
            last,
            ..
        } = read;

        refuse_foreign_key(self.keys, bill_id, &key, &entries)?;

        // Merged only while this device still holds the bill's key. A bill
        // forgotten while the fetch was in flight is not written back: it
        // would return with no key, and the next Share would mint a key
        // nobody else holds.
        let still_held = self
            .keys
            .read_bill_key(bill_id)?
            .is_some_and(|k| !k.is_empty());
        if !still_held {
            return Err(HostError::Sync {
                kind: SyncFailure::Forgotten,
                message: format!("{bill_id} was forgotten while it synced"),
            });
        }
        let merged = self.store.merge(bill_id, entries)?;
        let Some(cursors) = self.cursors else {
            return Ok(SyncResult {
                entries: merged.entries,
                refused: merged.refused,
                unopenable,
                too_new,
                channel: opened,
            });
        };
        let now = now.unwrap_or_else(SystemTime::now);
        let mut seen = base.as_ref().map(|b| b.seen.clone()).unwrap_or_default();
        seen.extend(opened.iter().map(|b| digest(b)));
        let mut refused = base.as_ref().map(|b| b.refused.clone()).unwrap_or_default();
        refused.extend(merged.refused);
        // In the order a merge of the whole channel gives them (§10.2).
        refused.sort_by(|a, b| {
            a.id.as_bytes()
                .cmp(b.id.as_bytes())
                .then(a.code.as_bytes().cmp(b.code.as_bytes()))
        });
        let cursor = Cursor {
            key,
            whole_at: base.as_ref().map_or(now, |b| b.whole_at),
            count: base.as_ref().map_or(0, |b| b.count) + count,
            first: base.as_ref().and_then(|b| b.first.clone()).or(first),
            last: last.or_else(|| base.as_ref().and_then(|b| b.last.clone())),
            seen,
            unopenable: base.as_ref().map_or(0, |b| b.unopenable) + unopenable,
            too_new: base.as_ref().map_or(0, |b| b.too_new) + too_new,
            refused,
        };
        let result = SyncResult {
            entries: merged.entries,
            refused: cursor.refused.clone(),
            unopenable: cursor.unopenable,
            too_new: cursor.too_new,
            channel: opened,
        };
        cursors.lock().insert(bill_id.to_owned(), cursor);
        Ok(result)
    }

    fn require_key(&self, bill_id: &str) -> Result<String> {
        // A keychain refuses while the session is locked. A poll that lands
        // then is a sync that could not run, and is reported as one.
        let key = self
            .keys
            .read_bill_key(bill_id)
            .map_err(|e| HostError::Sync {
                kind: SyncFailure::KeyLocked,
                message: format!("Cannot read the key for {bill_id}: {e}"),
            })?;
        match key {
            Some(key) if !key.is_empty() => Ok(key),
            _ => Err(HostError::Sync {
                kind: SyncFailure::NoKey,
                message: format!("No key for {bill_id}; it cannot be synced"),
            }),
        }
    }
}

/// What one pull keeps of the blobs it reads: each one that opens under the
/// bill's key, once, and of the rest only how many there were. A relay cannot
/// make a blob that opens, so what it answers beyond the bill's own entries
/// takes no memory once its page has been read.
struct Reading<'a> {
    key: &'a str,
    entries: Vec<Value>,
    opened: BTreeSet<String>,
    count: u64,
    unopenable: usize,
    too_new: usize,
    first: Option<String>,
    last: Option<String>,
}

impl<'a> Reading<'a> {
    fn new(key: &'a str) -> Self {
        Self {
            key,
            entries: Vec::new(),
            opened: BTreeSet::new(),
            count: 0,
            unopenable: 0,
            too_new: 0,
            first: None,
            last: None,
        }
    }

    fn add(&mut self, page: &[String]) {
        let Some(last) = page.last() else { return };
        self.count += page.len() as u64;
        if self.first.is_none() {
            self.first = page.first().cloned();
        }
        self.last = Some(last.clone());
        for blob in page {
            if self.opened.contains(blob) {
                continue;
            }
            // A frame from a later format is not a wrong key: the person needs
            // an update, not a new invite (§11.3).
            if let Err(e) = parse_sealed_frame(blob) {
                if e.code == code::SEALED_FUTURE_VERSION {
                    self.too_new += 1;
                    continue;
                }
            }
            match Sealing.open(blob, self.key) {
                Ok(entry) => {
                    self.entries.push(entry);
                    self.opened.insert(blob.clone());
                }
                // A foreign or altered blob is skipped rather than failing the
                // whole sync, so one bad blob cannot strand a bill.
                Err(_) => self.unopenable += 1,
            }
        }
    }
}

/// §9.4. Refuses `entries` when they hold `bill_id`'s create and it commits to
/// a key other than `key`.
///
/// A key handed over with a real bill's id opens whatever its maker sealed
/// under it: a copy of the bill with an entry only this device sees, and
/// everything this device writes then reaches nobody else. The bill's own
/// create names the key it was made with, so a log that disagrees is not
/// merged and a held log is not sealed under a key that is not its own.
///
/// The key is then discarded, when it is still the one held (§9.4): it opens
/// only what its maker sealed for this device, and kept it would refuse the
/// bill's real invite as a conflict. A key chosen since the sync began stays.
fn refuse_foreign_key(
    keys: &SplitsKeys<'_>,
    bill_id: &str,
    key: &str,
    entries: &[Value],
) -> Result<()> {
    let foreign = entries
        .iter()
        .any(|e| splitz_core::create_refuses_key(e, bill_id, key));
    if foreign {
        keys.forget_bill_if_still(bill_id, key)?;
        return Err(HostError::ForeignKey(bill_id.to_owned()));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_blob_read_twice_is_kept_once() {
        let key = splitz_core::zip321::base64url(&[7; 32]);
        let blob = Sealing
            .seal(&serde_json::json!({ "id": "a", "kind": "x" }), &key)
            .unwrap();
        let mut read = Reading::new(&key);
        read.add(&[blob.clone(), blob.clone()]);
        read.add(std::slice::from_ref(&blob));
        assert_eq!(
            (read.entries.len(), read.opened.len(), read.count),
            (1, 1, 3)
        );
    }
}
