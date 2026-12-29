using Microsoft.UI.Xaml; using Microsoft.UI.Xaml.Controls; using Microsoft.UI.Xaml.Controls.Primitives; using Microsoft.UI.Xaml.Media; using Microsoft.UI.Xaml.Shapes;
namespace OptiFin.App.Pages;
public partial class SearchPage {
  private ScrollViewer Scroll = null!;
  private StackPanel Results = null!;
  private ProgressRing Spinner = null!;
  private StackPanel Hint = null!;
  private TextBlock HintText = null!;
  private void InitializeComponent() {}
}
