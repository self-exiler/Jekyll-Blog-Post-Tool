using JekyllPostTool_App.Pages;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Navigation;

namespace JekyllPostTool_App;

public sealed partial class MainPage : Page
{
    private readonly Dictionary<NavigationViewItem, Type> _pages;

    internal TitleBar WindowTitleBar => ShellTitleBar;

    public MainPage()
    {
        InitializeComponent();
        _pages = new()
        {
            [ProjectItem] = typeof(ProjectPage),
            [AuthorsItem] = typeof(AuthorsPage),
            [PostHeaderItem] = typeof(PostPage),
            [PostBodyItem] = typeof(PostBodyPage),
            [AdvancedItem] = typeof(AdvancedPage)
        };
        Loaded += OnLoaded;
    }

    private void OnLoaded(object sender, RoutedEventArgs e)
    {
        Loaded -= OnLoaded;
        ContentFrame.Navigate(typeof(ProjectPage));
    }

    private void OnPaneToggleRequested(TitleBar sender, object args) =>
        NavView.IsPaneOpen = !NavView.IsPaneOpen;

    private void OnBackRequested(TitleBar sender, object args)
    {
        if (ContentFrame.CanGoBack)
        {
            ContentFrame.GoBack();
        }
    }

    private void OnNavigationSelectionChanged(NavigationView sender, NavigationViewSelectionChangedEventArgs args)
    {
        if (args.SelectedItem is NavigationViewItem item &&
            _pages.TryGetValue(item, out var pageType) &&
            ContentFrame.CurrentSourcePageType != pageType)
        {
            ContentFrame.Navigate(pageType);
        }
    }

    private void OnNavigated(object sender, NavigationEventArgs args)
    {
        NavView.SelectedItem = _pages.First(entry => entry.Value == args.SourcePageType).Key;
    }
}
