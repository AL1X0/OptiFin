using Microsoft.UI.Xaml; using Microsoft.UI.Xaml.Controls; using Microsoft.UI.Xaml.Controls.Primitives; using Microsoft.UI.Xaml.Media; using Microsoft.UI.Xaml.Shapes;
namespace OptiFin.App.Pages;
public partial class LibraryPage {
  private TextBlock Title = null!;
  private TextBlock Count = null!;
  private OptiFin.App.Controls.WrapPanel Toolbar = null!;
  private GridView Items = null!;
  private StackPanel AlphaIndex = null!;
  private ProgressRing Spinner = null!;
  private TextBlock Empty = null!;
  private void InitializeComponent() {}
}
