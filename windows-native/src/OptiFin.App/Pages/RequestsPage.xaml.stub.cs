using Microsoft.UI.Xaml; using Microsoft.UI.Xaml.Controls; using Microsoft.UI.Xaml.Controls.Primitives; using Microsoft.UI.Xaml.Media; using Microsoft.UI.Xaml.Shapes;
namespace OptiFin.App.Pages;
public partial class RequestsPage {
  private ScrollViewer Scroll = null!;
  private StackPanel Body = null!;
  private StackPanel Head = null!;
  private StackPanel Pinned = null!;
  private StackPanel Blocks = null!;
  private StackPanel Results = null!;
  private ProgressRing Spinner = null!;
  private void InitializeComponent() {}
}
