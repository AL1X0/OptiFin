using Microsoft.UI.Xaml; using Microsoft.UI.Xaml.Controls; using Microsoft.UI.Xaml.Controls.Primitives; using Microsoft.UI.Xaml.Media; using Microsoft.UI.Xaml.Shapes;
namespace OptiFin.App.Pages;
public partial class ShellPage {
  private Frame ContentFrame = null!;
  private Grid TopBar = null!;
  private Border SolidBar = null!;
  private Grid BarContent = null!;
  private ColumnDefinition CaptionColumn = null!;
  private Button BackButton = null!;
  private StackPanel Brand = null!;
  private Image Logo = null!;
  private TextBlock ServerName = null!;
  private StackPanel Tabs = null!;
  private Grid DragArea = null!;
  private Grid SearchBox = null!;
  private TextBox SearchInput = null!;
  private Button SearchClear = null!;
  private Button UpdateButton = null!;
  private Button PartyButton = null!;
  private FontIcon PartyIcon = null!;
  private TextBlock PartyLabel = null!;
  private Button ProfileButton = null!;
  private Border AvatarHost = null!;
  private TextBlock UserName = null!;
  private Border SelectionBar = null!;
  private TextBlock SelectionCount = null!;
  private Button SelectionPlayed = null!;
  private Button SelectionUnplayed = null!;
  private Button SelectionFavorite = null!;
  private Button SelectionMore = null!;
  private Button SelectionClose = null!;
  private StackPanel Notices = null!;
  private void InitializeComponent() {}
}
