using Microsoft.UI.Xaml; using Microsoft.UI.Xaml.Controls; using Microsoft.UI.Xaml.Controls.Primitives; using Microsoft.UI.Xaml.Media; using Microsoft.UI.Xaml.Shapes;
namespace OptiFin.App.Pages;
public partial class HomePage {
  private ScrollViewer Scroll = null!;
  private StackPanel Body = null!;
  private StackPanel ErrorPanel = null!;
  private TextBlock ErrorText = null!;
  private Button RetryButton = null!;
  private void InitializeComponent() {}
}
