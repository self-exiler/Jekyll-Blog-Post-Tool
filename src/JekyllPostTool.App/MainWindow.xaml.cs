using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Windows.Graphics;

namespace JekyllPostTool_App;

public sealed partial class MainWindow : Window
{
    public MainWindow()
    {
        InitializeComponent();

        ExtendsContentIntoTitleBar = true;
        SetTitleBar(Shell.WindowTitleBar);
        AppWindow.SetIcon("Assets/AppIcon.ico");
        AppWindow.TitleBar.PreferredHeightOption = TitleBarHeightOption.Tall;

        // XamlRoot 在内容载入后才可用，届时再做 DPI 换算与窗口尺寸设置
        ((FrameworkElement)Content).Loaded += OnContentLoaded;
    }

    /// <summary>
    /// 按逻辑像素设置首选尺寸，并限制在当前显示器的工作区内。
    /// </summary>
    private void OnContentLoaded(object sender, RoutedEventArgs e)
    {
        ((FrameworkElement)sender).Loaded -= OnContentLoaded;

        var scale = Content.XamlRoot?.RasterizationScale ?? 1.0;
        if (double.IsNaN(scale) || scale <= 0)
        {
            scale = 1.0;
        }

        var display = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Nearest);
        var area = display.WorkArea;
        var width = Math.Min((int)Math.Round(1200 * scale), area.Width);
        var height = Math.Min((int)Math.Round(800 * scale), area.Height);
        AppWindow.MoveAndResize(new RectInt32(
            area.X + (area.Width - width) / 2,
            area.Y + Math.Min(area.Height / 10, area.Height - height),
            width,
            height), display);

        if (AppWindow.Presenter is OverlappedPresenter presenter)
        {
            presenter.PreferredMinimumWidth = Math.Min((int)Math.Round(900 * scale), area.Width);
            presenter.PreferredMinimumHeight = Math.Min((int)Math.Round(600 * scale), area.Height);
        }
    }
}
