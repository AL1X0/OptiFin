using Microsoft.UI.Xaml; using Microsoft.UI.Xaml.Controls; using Microsoft.UI.Xaml.Controls.Primitives; using Microsoft.UI.Xaml.Media; using Microsoft.UI.Xaml.Shapes;
namespace OptiFin.App.Pages;
public partial class DetailsPage {
  private ScrollViewer Scroll = null!;
  private StackPanel Body = null!;
  private ProgressRing Spinner = null!;
  private TextBlock ErrorText = null!;
  private void InitializeComponent() {}
}
