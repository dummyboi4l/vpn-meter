use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum View {
    Panel,
    Widget,
    Speed,
}

impl View {
    pub(crate) const fn minimum(self) -> [u32; 2] {
        match self {
            Self::Panel => [320, 320],
            Self::Widget => [276, 246],
            Self::Speed => [252, 68],
        }
    }
}

#[derive(Debug, Deserialize, Serialize)]
#[serde(default)]
pub(crate) struct WindowSizes {
    panel: [u32; 2],
    widget: [u32; 2],
}

impl Default for WindowSizes {
    fn default() -> Self {
        Self {
            panel: [434, 696],
            widget: [356, 368],
        }
    }
}

impl WindowSizes {
    pub(crate) fn fit(&self, view: View, available: [u32; 2]) -> [u32; 2] {
        let size = match view {
            View::Panel => self.panel,
            View::Widget => self.widget,
            View::Speed => View::Speed.minimum(),
        };
        let min = view.minimum();
        std::array::from_fn(|axis| size[axis].max(min[axis]).min(available[axis].max(1)))
    }

    pub(crate) fn remember(&mut self, view: View, size: [u32; 2]) -> bool {
        if size
            .into_iter()
            .zip(view.minimum())
            .any(|(value, min)| value < min)
        {
            return false;
        }
        let saved = match view {
            View::Panel => &mut self.panel,
            View::Widget => &mut self.widget,
            View::Speed => return false,
        };
        if *saved == size {
            return false;
        }
        *saved = size;
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sizes_survive_reload_and_popup_never_overwrites_them() {
        let mut sizes = WindowSizes::default();
        assert!(sizes.remember(View::Panel, [650, 510]));
        assert!(sizes.remember(View::Widget, [282, 258]));
        assert!(!sizes.remember(View::Speed, [350, 100]));
        let restored: WindowSizes =
            serde_json::from_value(serde_json::to_value(&sizes).unwrap()).unwrap();
        assert_eq!(restored.fit(View::Panel, [1200, 900]), [650, 510]);
        assert_eq!(restored.fit(View::Widget, [1200, 900]), [282, 258]);
        assert_eq!(restored.fit(View::Speed, [1200, 900]), [252, 68]);
    }

    #[test]
    fn smaller_dpi_adjusted_work_area_clamps_only_the_displayed_size() {
        let sizes: WindowSizes =
            serde_json::from_str(r#"{"panel":[800,900],"widget":[10,10]}"#).unwrap();
        assert_eq!(sizes.fit(View::Panel, [520, 600]), [520, 600]);
        assert_eq!(sizes.fit(View::Panel, [1300, 1000]), [800, 900]);
        assert_eq!(sizes.fit(View::Widget, [260, 200]), [260, 200]);
        assert_eq!(sizes.fit(View::Widget, [520, 600]), View::Widget.minimum());
    }
}
