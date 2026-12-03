//! 应用外壳：对偶 `App.xaml.cs` 的手写组合根与 `MainPage.xaml(.cs)` 的 NavigationView 导航。
//!
use windows::Foundation::TypedEventHandler;
use windows_core::{Error, IInspectable, Interface, Ref, Result as WinResult, HSTRING};

use winui3::Microsoft::UI::Xaml::Controls::{
    Frame, NavigationView, NavigationViewBackButtonVisible, NavigationViewItem,
    NavigationViewItemHeader, NavigationViewPaneDisplayMode,
    NavigationViewSelectionChangedEventArgs, Symbol, SymbolIcon, TitleBar, XamlControlsResources,
};
use winui3::Microsoft::UI::Xaml::{
    Application, LaunchActivatedEventArgs, Markup::IXamlType, Navigation::NavigatedEventHandler,
    Window,
};
use winui3::{xaml_typename, XamlAppOverrides, XamlCustomType};

use crate::pages::{
    advanced::AdvancedPage, authors::AuthorsPage, post_body::PostBodyPage,
    post_header::PostHeaderPage, project::ProjectPage,
};
use crate::{pages, widgets};

/// 页面类型名（对偶 XAML 的 `x:Class`）：`Frame` 导航与元数据解析共用同一组字符串。
const PROJECT_PAGE: &str = "ProjectPage";
const AUTHORS_PAGE: &str = "AuthorsPage";
const POST_HEADER_PAGE: &str = "PostHeaderPage";
const POST_BODY_PAGE: &str = "PostBodyPage";
const ADVANCED_PAGE: &str = "AdvancedPage";

const NAV_ITEMS: [(&str, &str, Symbol); 5] = [
    ("项目", PROJECT_PAGE, Symbol::Folder),
    ("作者", AUTHORS_PAGE, Symbol::Contact),
    ("博文头信息", POST_HEADER_PAGE, Symbol::Edit),
    ("博文正文", POST_BODY_PAGE, Symbol::Document),
    ("高级功能", ADVANCED_PAGE, Symbol::Setting),
];

const PANE_WIDTH: f64 = 240.0;
const EXPANDED_MODE_THRESHOLD: f64 = 1050.0;

/// 窗口标题。
const APP_TITLE: &str = "Jekyll 博文工具";

pub struct App;

impl XamlAppOverrides for App {
    fn OnLaunched(
        &self,
        base: &Application,
        _args: Option<&LaunchActivatedEventArgs>,
    ) -> WinResult<()> {
        launch(base).inspect_err(|error| {
            crate::runtime::append_crash_log(&format!("加载主窗口失败：{error:?}"));
        })
    }

    /// `Frame` 按类型名找页面：本项目那五页交给各自的 `Activatable`，其余回落控件元数据提供器。
    fn TryResolveXamlType(&self, full_name: &HSTRING) -> WinResult<IXamlType> {
        if full_name == PROJECT_PAGE {
            XamlCustomType::<ProjectPage>::for_page(full_name)
        } else if full_name == AUTHORS_PAGE {
            XamlCustomType::<AuthorsPage>::for_page(full_name)
        } else if full_name == POST_HEADER_PAGE {
            XamlCustomType::<PostHeaderPage>::for_page(full_name)
        } else if full_name == POST_BODY_PAGE {
            XamlCustomType::<PostBodyPage>::for_page(full_name)
        } else if full_name == ADVANCED_PAGE {
            XamlCustomType::<AdvancedPage>::for_page(full_name)
        } else {
            Err(Error::empty())
        }
    }
}

fn launch(app: &Application) -> WinResult<()> {
    let resources = app.Resources()?;
    resources
        .MergedDictionaries()?
        .Append(&XamlControlsResources::new()?)?;
    widgets::load_gallery_styles(&resources)?;

    let frame = pages::content_frame()?;
    let title_bar = TitleBar::new()?;
    let navigation = build_navigation(&frame, &title_bar)?;
    let root = widgets::grid(&[pages::Length::Auto, pages::Length::Star(1.0)], &[])?;
    widgets::place(&navigation, 1, 0)?;
    widgets::put(&root, &title_bar)?;
    widgets::put(&root, &navigation)?;

    let window = Window::new()?;
    window.SetContent(&root)?;
    crate::services::attach_window(&window);
    crate::window::configure(&window, &title_bar, APP_TITLE)?;
    frame.Navigate2(&xaml_typename(PROJECT_PAGE))?;
    window.Activate()
}

fn build_navigation(frame: &Frame, title_bar: &TitleBar) -> WinResult<NavigationView> {
    let navigation = NavigationView::new()?;
    navigation.SetIsBackButtonVisible(NavigationViewBackButtonVisible::Collapsed)?;
    navigation.SetIsPaneToggleButtonVisible(false)?;
    navigation.SetIsSettingsVisible(false)?;
    navigation.SetIsTabStop(false)?;
    navigation.SetOpenPaneLength(PANE_WIDTH)?;
    navigation.SetExpandedModeThresholdWidth(EXPANDED_MODE_THRESHOLD)?;
    navigation.SetPaneDisplayMode(NavigationViewPaneDisplayMode::Auto)?;
    navigation.SetContent(frame)?;

    let items = navigation.MenuItems()?;
    let mut entries = Vec::with_capacity(NAV_ITEMS.len());
    for (label, page, symbol) in NAV_ITEMS {
        if page == POST_HEADER_PAGE {
            let group = NavigationViewItemHeader::new()?;
            group.SetContent(&widgets::boxed_str("博文")?)?;
            items.Append(&group)?;
        }

        let item = NavigationViewItem::new()?;
        item.SetContent(&widgets::boxed_str(label)?)?;
        item.SetIcon(&SymbolIcon::CreateInstanceWithSymbol(symbol)?)?;
        if page == ADVANCED_PAGE {
            navigation.FooterMenuItems()?.Append(&item)?;
        } else {
            items.Append(&item)?;
        }
        entries.push((item, page));
    }

    wire_navigation(&navigation, frame, title_bar, entries)?;
    Ok(navigation)
}

fn wire_title_bar(
    navigation: &NavigationView,
    frame: &Frame,
    title_bar: &TitleBar,
) -> WinResult<()> {
    title_bar.SetIsPaneToggleButtonVisible(true)?;
    let pane = navigation.clone();
    title_bar.PaneToggleRequested(&TypedEventHandler::<TitleBar, IInspectable>::new(
        move |_, _| pane.SetIsPaneOpen(!pane.IsPaneOpen()?),
    ))?;
    let frame = frame.clone();
    title_bar.BackRequested(&TypedEventHandler::<TitleBar, IInspectable>::new(
        move |_, _| {
            if frame.CanGoBack()? {
                frame.GoBack()?;
            }
            Ok(())
        },
    ))?;
    Ok(())
}

fn wire_navigation(
    navigation: &NavigationView,
    frame: &Frame,
    title_bar: &TitleBar,
    entries: Vec<(NavigationViewItem, &'static str)>,
) -> WinResult<()> {
    wire_title_bar(navigation, frame, title_bar)?;
    let target = frame.clone();
    let pages = entries.clone();
    navigation.SelectionChanged(&TypedEventHandler::new(
        move |_: Ref<NavigationView>, args: Ref<NavigationViewSelectionChangedEventArgs>| {
            let Some(item) = args
                .as_ref()
                .and_then(|args| args.SelectedItem().ok())
                .and_then(|item| item.cast::<NavigationViewItem>().ok())
            else {
                return Ok(());
            };
            if let Some((_, page)) = pages.iter().find(|(entry, _)| *entry == item) {
                let page_type = xaml_typename(page);
                if target.CurrentSourcePageType()?.Name != page_type.Name {
                    target.Navigate2(&page_type)?;
                }
            }
            Ok(())
        },
    ))?;

    let pane = navigation.downgrade()?;
    let title_bar = title_bar.downgrade()?;
    frame.Navigated(&NavigatedEventHandler::new(move |sender, args| {
        let (Some(sender), Some(args)) = (sender.as_ref(), args.as_ref()) else {
            return Ok(());
        };
        let source = args.SourcePageType()?.Name;
        if let (Some(pane), Some((item, _))) = (
            pane.upgrade(),
            entries.iter().find(|(_, page)| source == *page),
        ) {
            pane.SetSelectedItem(item)?;
        }
        if let Some(title_bar) = title_bar.upgrade() {
            title_bar.SetIsBackButtonVisible(sender.cast::<Frame>()?.CanGoBack()?)?;
        }
        Ok(())
    }))?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 启动时写死了两件事：默认高亮首项、直接导航到 `PROJECT_PAGE`。
    /// 二者必须指同一页，否则一进来就是「高亮项目、显示别的页」。
    #[test]
    fn first_nav_item_is_the_startup_page() {
        assert_eq!(NAV_ITEMS[0], ("项目", PROJECT_PAGE, Symbol::Folder));
    }
}
