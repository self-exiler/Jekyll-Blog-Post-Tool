//! 博文正文页（对偶 `Pages/PostBodyPage.xaml(.cs)`）。
//!
//! 与 .NET 版的差异全部来自「代码构建 UI」与投影缺件：
//! - `MarkdownTextBlock`（CommunityToolkit）不在 Rust 投影里，实时预览由本项目的
//!   [`crate::md_render`] + [`crate::markdown_view`] 近似渲染：标题/粗斜体/删除线/行内码/
//!   链接/引用/列表/表格/代码块都有对应形态，图片降级为灰色 `[图片]` 占位、脚注与 HTML 按文本走；
//!
//! 编辑动作全部走 [`crate::markdown_edit`] 的纯函数（输入「文本 + 选区」，输出「新文本 + 新选区」），
//! 页面只负责读控件、写控件、把正文同步进共享编辑态。
//!
//! [`Services::post_form`] 与头信息页同源：`TextChanged` 实时写回，
//! 所以任何动作执行前都不必再手动同步（对偶 .NET 的 `SyncBodyFromTextBox`）。

use std::sync::{Arc, Mutex};

use windows::UI::Color;
use windows_core::{Interface, Param, Result as WinResult};
use winui3::Microsoft::UI::Dispatching::DispatcherQueueTimer;
use winui3::Microsoft::UI::Xaml::{
    Automation::AutomationProperties,
    Controls::{
        AppBarButton, AppBarSeparator, Border, Button, CheckBox, ColumnDefinition, CommandBar,
        CommandBarDefaultLabelPosition, FontIcon, Grid, IconElement, Page,
        Primitives::ToggleButton, StackPanel, Symbol, SymbolIcon, TextBlock, TextBox, ToolTipService,
    },
    HorizontalAlignment,
    Media::{FontFamily, SolidColorBrush},
    RoutedEventHandler, VerticalAlignment,
};

use super::{
    bind, page_header, post_actions, refresh_of, through, Length, PageLifecycle, PostActions, Slot,
};
use crate::actions::{post, Refresh};
use crate::markdown_edit::{self, Edit, Selection};
use crate::markdown_view;
use crate::md_render;
use crate::runtime::{restart_timer, Debounce};
use crate::services::Services;
use crate::widgets;

/// 预览防抖，与原版 `_previewTimer` 的 300 ms 一致。
const PREVIEW_DEBOUNCE_MS: u64 = 300;
const COLUMN_SPACING: f64 = 12.0;

#[derive(Default)]
pub struct PostBodyPage {
    /// 预览防抖的宿主，理由同头信息页：委托不是 `Send`，交给页面结构体保活。
    debounce: Mutex<Option<Debounce>>,
    slot: Slot,
}

crate::xaml_page!(PostBodyPage);

struct Controls {
    root: Grid,
    editor: TextBox,
    editor_grid: Grid,
    preview_column: ColumnDefinition,
    preview_border: Border,
    preview_panel: StackPanel,
    preview_toggle: ToggleButton,
    import: Button,
    replace: CheckBox,
    alt: TextBox,
    insert: Button,
    target_directory: TextBlock,
    commands: PostActions,
}

impl PageLifecycle for PostBodyPage {
    fn entered(&self, base: &Page) -> WinResult<()> {
        let services = crate::services::services();
        let controls = Arc::new(build_controls(&services, &through(&self.slot))?);
        let timer = self.start_debounce(&services, &controls)?;

        let refresh = refresh_of({
            let services = Arc::clone(&services);
            let controls = Arc::clone(&controls);
            move || push_to_controls(&services, &controls)
        });
        bind(&self.slot, Some(Arc::clone(&refresh)));

        wire_inputs(&services, &controls, &timer, &refresh)?;

        base.SetContent(&controls.root)?;
        push_to_controls(&services, &controls);
        Ok(())
    }

    fn departed(&self) {
        bind(&self.slot, None);
        let mut guard = self
            .debounce
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(debounce) = guard.as_mut() {
            let _ = debounce.stop();
        }
        *guard = None;
    }
}

impl PostBodyPage {
    /// 建防抖：到期只把正文推给预览块（不重建控件树）。
    fn start_debounce(
        &self,
        services: &Arc<Services>,
        controls: &Arc<Controls>,
    ) -> WinResult<DispatcherQueueTimer> {
        let tick_services = Arc::clone(services);
        let tick_controls = Arc::clone(controls);
        let debounce = Debounce::new(PREVIEW_DEBOUNCE_MS, move || {
            push_preview(&tick_services, &tick_controls);
        })?;

        let handle = debounce.handle();
        *self
            .debounce
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(debounce);
        Ok(handle)
    }
}

// ---------------------------------------------------------------- 控件树

fn build_controls(services: &Arc<Services>, actions_refresh: &Refresh) -> WinResult<Controls> {
    let form = services.form();
    let project_selected = services.project.current().is_some();

    let commands = post_actions(Arc::clone(services), Arc::clone(actions_refresh))?;
    let header = page_header(
        "博文正文",
        "编辑 Markdown 正文并查看实时预览。",
        Some(&commands.root),
    )?;

    let import = widgets::button("导入正文…")?;
    let replace = widgets::check_box("替换而非追加", form.replace_body_on_import)?;
    replace.SetVerticalAlignment(VerticalAlignment::Center)?;
    let import_row = widgets::hstack(COLUMN_SPACING)?;
    widgets::add(&import_row, &import)?;
    widgets::add(&import_row, &replace)?;

    let alt_label = widgets::body_text("alt 文本")?;
    alt_label.SetVerticalAlignment(VerticalAlignment::Center)?;
    let alt = widgets::text_box("", &form.alt_text)?;
    AutomationProperties::SetName(&alt, &widgets::hs("alt 文本"))?;
    widgets::placeholder(&alt, "留空则生成 ![](...)；图片将插入到正文光标处")?;
    let insert = widgets::button("插入图片…")?;
    widgets::enabled(&insert, form.can_insert_images(project_selected))?;
    let target_directory = widgets::muted_text(&form.target_directory(project_selected))?;

    let image_row = widgets::grid(&[], &[Length::Auto, Length::Star(1.0), Length::Auto])?;
    image_row.SetColumnSpacing(COLUMN_SPACING)?;
    widgets::place(&alt_label, 0, 0)?;
    widgets::put(&image_row, &alt_label)?;
    widgets::place(&alt, 0, 1)?;
    widgets::put(&image_row, &alt)?;
    widgets::place(&insert, 0, 2)?;
    widgets::put(&image_row, &insert)?;

    let file_actions = widgets::vstack(8.0)?;
    widgets::add(&file_actions, &import_row)?;
    widgets::add(&file_actions, &image_row)?;
    widgets::add(&file_actions, &target_directory)?;
    let file_card = widgets::card(&file_actions)?;
    file_card.SetPadding(widgets::thickness(12.0))?;

    let editor = widgets::body_editor("在此编辑博文正文，或使用上方工具导入/插入内容…")?;
    AutomationProperties::SetName(&editor, &widgets::hs("Markdown 正文"))?;
    let toolbar = build_toolbar(&editor)?;
    let preview_toggle = preview_button()?;

    let toolbar_row = widgets::grid(&[], &[Length::Star(1.0), Length::Auto])?;
    toolbar_row.SetColumnSpacing(COLUMN_SPACING)?;
    widgets::put(&toolbar_row, &toolbar)?;
    widgets::place(&preview_toggle, 0, 1)?;
    widgets::put(&toolbar_row, &preview_toggle)?;

    let preview_panel = widgets::vstack(8.0)?;
    let preview_border = widgets::card(&widgets::scroll_viewer(&preview_panel)?)?;
    preview_border.SetPadding(widgets::insets(12.0, 10.0, 12.0, 10.0))?;
    let editor_grid = widgets::grid(&[], &[])?;
    editor_grid.SetColumnSpacing(COLUMN_SPACING)?;
    widgets::append_column(&editor_grid, &Length::Star(1.0))?;
    let preview_column = widgets::append_column(&editor_grid, &Length::Star(1.0))?;
    widgets::place(&editor, 0, 0)?;
    widgets::put(&editor_grid, &editor)?;
    widgets::place(&preview_border, 0, 1)?;
    widgets::put(&editor_grid, &preview_border)?;

    let editing = widgets::grid(&[Length::Auto, Length::Star(1.0)], &[])?;
    editing.SetRowSpacing(8.0)?;
    widgets::put(&editing, &toolbar_row)?;
    widgets::place(&editor_grid, 1, 0)?;
    widgets::put(&editing, &editor_grid)?;
    let editor_card = widgets::card(&editing)?;
    editor_card.SetPadding(widgets::thickness(12.0))?;

    let root = widgets::grid(&[Length::Auto, Length::Auto, Length::Star(1.0)], &[])?;
    root.SetRowSpacing(16.0)?;
    widgets::put(&root, &header.root)?;
    widgets::place(&file_card, 1, 0)?;
    widgets::put(&root, &file_card)?;
    widgets::place(&editor_card, 2, 0)?;
    widgets::put(&root, &editor_card)?;

    Ok(Controls {
        root,
        editor,
        editor_grid,
        preview_column,
        preview_border,
        preview_panel,
        preview_toggle,
        import,
        replace,
        alt,
        insert,
        target_directory,
        commands,
    })
}

fn preview_button() -> WinResult<ToggleButton> {
    let content = widgets::hstack(6.0)?;
    let icon = glyph("\u{E890}")?;
    icon.SetFontSize(14.0)?;
    widgets::add(&content, &icon)?;
    widgets::add(&content, &widgets::body_text("预览")?)?;
    let button = ToggleButton::new()?;
    button.SetContent(&content)?;
    button.SetVerticalAlignment(VerticalAlignment::Center)?;
    button.SetIsChecked(&widgets::bool_reference(true)?)?;
    AutomationProperties::SetName(&button, &widgets::hs("切换实时预览"))?;
    ToolTipService::SetToolTip(&button, &widgets::boxed_str("切换 Markdown 实时预览")?)?;
    Ok(button)
}

/// 窄窗口由 CommandBar 把放不下的操作移入溢出菜单。
fn build_toolbar(editor: &TextBox) -> WinResult<CommandBar> {
    let toolbar = CommandBar::new()?;
    toolbar.SetDefaultLabelPosition(CommandBarDefaultLabelPosition::Collapsed)?;
    toolbar.SetHorizontalAlignment(HorizontalAlignment::Left)?;
    toolbar.SetPadding(widgets::thickness(0.0))?;
    toolbar.SetBackground(&SolidColorBrush::CreateInstanceWithColor(Color::default())?)?;
    AutomationProperties::SetName(&toolbar, &widgets::hs("Markdown 格式"))?;
    let items = toolbar.PrimaryCommands()?;

    add_tool(
        &toolbar,
        "粗体",
        &SymbolIcon::CreateInstanceWithSymbol(Symbol::Bold)?,
        editor,
        |selection| markdown_edit::wrap("**", selection),
    )?;
    add_tool(
        &toolbar,
        "斜体",
        &SymbolIcon::CreateInstanceWithSymbol(Symbol::Italic)?,
        editor,
        |selection| markdown_edit::wrap("*", selection),
    )?;
    add_tool(
        &toolbar,
        "删除线",
        &glyph("\u{EDE0}")?,
        editor,
        |selection| markdown_edit::wrap("~~", selection),
    )?;
    items.Append(&AppBarSeparator::new()?)?;

    add_tool(
        &toolbar,
        "二级标题",
        &text_icon("H2", 14.0)?,
        editor,
        |selection| markdown_edit::line_prefix("## ", selection),
    )?;
    add_tool(
        &toolbar,
        "三级标题",
        &text_icon("H3", 14.0)?,
        editor,
        |selection| markdown_edit::line_prefix("### ", selection),
    )?;
    add_tool(
        &toolbar,
        "引用",
        &text_icon("“", 20.0)?,
        editor,
        |selection| markdown_edit::line_prefix("> ", selection),
    )?;
    items.Append(&AppBarSeparator::new()?)?;

    add_tool(
        &toolbar,
        "行内代码",
        &text_icon("</>", 14.0)?,
        editor,
        |selection| markdown_edit::wrap("`", selection),
    )?;
    add_tool(
        &toolbar,
        "代码块",
        &glyph("\u{E943}")?,
        editor,
        markdown_edit::code_block,
    )?;
    add_tool(
        &toolbar,
        "链接",
        &SymbolIcon::CreateInstanceWithSymbol(Symbol::Link)?,
        editor,
        markdown_edit::link,
    )?;
    items.Append(&AppBarSeparator::new()?)?;

    add_tool(
        &toolbar,
        "无序列表",
        &SymbolIcon::CreateInstanceWithSymbol(Symbol::Bullets)?,
        editor,
        |selection| markdown_edit::line_prefix("- ", selection),
    )?;
    add_tool(
        &toolbar,
        "有序列表",
        &text_icon("1.", 14.0)?,
        editor,
        |selection| markdown_edit::line_prefix("1. ", selection),
    )?;
    add_tool(
        &toolbar,
        "插入表格",
        &glyph("\u{F0E2}")?,
        editor,
        markdown_edit::table,
    )?;

    Ok(toolbar)
}

fn add_tool<F>(
    toolbar: &CommandBar,
    label: &str,
    icon: impl Param<IconElement>,
    editor: &TextBox,
    apply: F,
) -> WinResult<()>
where
    F: Fn(&Selection) -> Edit + Send + 'static,
{
    let button = AppBarButton::new()?;
    button.SetLabel(&widgets::hs(label))?;
    button.SetIcon(icon)?;

    let editor = editor.clone();
    button.Click(&RoutedEventHandler::new(move |_, _| {
        let _ = apply_edit(&editor, &apply);
        Ok(())
    }))?;
    toolbar.PrimaryCommands()?.Append(&button)
}

fn glyph(text: &str) -> WinResult<FontIcon> {
    let icon = FontIcon::new()?;
    icon.SetGlyph(&widgets::hs(text))?;
    Ok(icon)
}

fn text_icon(text: &str, size: f64) -> WinResult<FontIcon> {
    let icon = glyph(text)?;
    icon.SetFontFamily(&FontFamily::CreateInstanceWithName(&widgets::hs(
        "Segoe UI",
    ))?)?;
    icon.SetFontSize(size)?;
    Ok(icon)
}

/// 读控件 → 纯函数编辑 → 写回控件 → 光标还给编辑器。
///
/// 写回会触发一次 `TextChanged`，正文因此自动同步进共享编辑态
/// （对偶原版每次编辑后调用的 `SyncBodyFromTextBox`）。
fn apply_edit<F>(editor: &TextBox, apply: F) -> WinResult<()>
where
    F: Fn(&Selection) -> Edit,
{
    let selection = widgets::snapshot(editor)?;
    let edit = apply(&selection);
    widgets::apply_edit(editor, &edit)?;
    widgets::focus(editor)
}

// ---------------------------------------------------------------- 事件接线

fn wire_inputs(
    services: &Arc<Services>,
    controls: &Arc<Controls>,
    timer: &DispatcherQueueTimer,
    refresh: &Refresh,
) -> WinResult<()> {
    // 正文：实时写回 + 重启预览防抖
    let editor = controls.editor.clone();
    let pull_services = Arc::clone(services);
    let pull_timer = timer.clone();
    widgets::on_text_changed(&controls.editor, move || {
        let body = widgets::value_of(&editor);
        pull_services.edit_form(|form| form.set_body(body));
        let _ = restart_timer(&pull_timer);
    })?;

    // alt 文本与「替换而非追加」都不影响预览，写完即可
    let alt = controls.alt.clone();
    let alt_services = Arc::clone(services);
    widgets::on_text_changed(&controls.alt, move || {
        let value = widgets::value_of(&alt);
        alt_services.edit_form(|form| form.alt_text = value);
    })?;

    let replace_services = Arc::clone(services);
    widgets::on_check_changed(&controls.replace, move |checked| {
        replace_services.edit_form(|form| form.replace_body_on_import = checked);
    })?;

    // 导入正文：原版固定追加到末尾（`InsertAtCursor(Body, imported, null)`），不传光标
    widgets::on_click(&controls.import, {
        let services = Arc::clone(services);
        let refresh = Arc::clone(refresh);
        move || post::import_body(Arc::clone(&services), None, Arc::clone(&refresh))
    })?;

    let editor = controls.editor.clone();
    widgets::on_click(&controls.insert, {
        let services = Arc::clone(services);
        let refresh = Arc::clone(refresh);
        move || {
            let caret = widgets::caret_of(&editor);
            post::insert_images(Arc::clone(&services), caret, Arc::clone(&refresh))
        }
    })?;

    // 预览开关：收起时把列宽压成 0（对偶 `OnPreviewToggleClick` 的两行赋值）
    let grid = controls.editor_grid.clone();
    let border = controls.preview_border.clone();
    let column = controls.preview_column.clone();
    let update_preview = RoutedEventHandler::new(move |sender, _| {
        let Some(sender) = sender.as_ref() else {
            return Ok(());
        };
        let show = sender.cast::<ToggleButton>()?.IsChecked()?.Value()?;
        widgets::visible(&border, show)?;
        let width = if show {
            Length::Star(1.0)
        } else {
            Length::Pixel(0.0)
        };
        widgets::set_column_width(&column, &width)?;
        grid.SetColumnSpacing(if show { COLUMN_SPACING } else { 0.0 })
    });
    controls.preview_toggle.Checked(&update_preview)?;
    controls.preview_toggle.Unchecked(&update_preview)?;
    Ok(())
}

// ---------------------------------------------------------------- 状态 → 控件

fn push_to_controls(services: &Services, controls: &Controls) {
    let form = services.form();
    let project_selected = services.project.current().is_some();

    let _ = widgets::set_value(&controls.alt, &form.alt_text);
    let _ = widgets::set_checked(&controls.replace, form.replace_body_on_import);
    let _ = widgets::enabled(&controls.insert, form.can_insert_images(project_selected));
    let _ = widgets::set_block_text(
        &controls.target_directory,
        &form.target_directory(project_selected),
    );
    let _ = controls.commands.set_busy(form.is_busy);

    // 正文是这一页的主体：直接推，不等防抖（防抖只服务连续按键）
    let _ = widgets::set_value(&controls.editor, &form.body);
    push_preview(services, controls);
}

fn push_preview(services: &Services, controls: &Controls) {
    let form = services.form();
    let panel = &controls.preview_panel;
    let _ = widgets::clear_children(panel);
    if form.body.trim().is_empty() {
        if let Ok(hint) = widgets::muted_text("正文为空：编辑后这里显示渲染后的 Markdown 预览")
        {
            let _ = widgets::add(panel, &hint);
        }
        return;
    }
    let _ = markdown_view::render(&md_render::parse(&form.body), panel);
}
