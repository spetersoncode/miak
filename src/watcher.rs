use std::path::Path;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use anyhow::Result;
use notify::{Event, RecommendedWatcher, RecursiveMode, Watcher};

pub struct PresetWatcher {
    _watcher: RecommendedWatcher,
    dirty: Arc<AtomicBool>,
}

impl PresetWatcher {
    pub fn new(dirs: &[&Path]) -> Result<Self> {
        let dirty = Arc::new(AtomicBool::new(false));
        let dirty_cb = dirty.clone();
        let mut watcher = notify::recommended_watcher(move |res: notify::Result<Event>| {
            if let Ok(ev) = res {
                use notify::EventKind::*;
                if matches!(ev.kind, Modify(_) | Create(_) | Remove(_)) {
                    dirty_cb.store(true, Ordering::Relaxed);
                }
            }
        })?;
        for d in dirs {
            watcher.watch(d, RecursiveMode::Recursive)?;
        }
        Ok(Self {
            _watcher: watcher,
            dirty,
        })
    }

    pub fn poll_changed(&self) -> bool {
        self.dirty.swap(false, Ordering::Relaxed)
    }
}
