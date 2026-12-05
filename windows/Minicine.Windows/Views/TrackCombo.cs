using System.Windows;
using System.Windows.Controls;

namespace MinicineWin;

/// A ComboBox whose closed face reads "[icon] Audio  Japanese" (short name) while the open list shows full track labels.
/// Template: TrackComboStyle in Theme.xaml.
public class TrackCombo : ComboBox
{
    public static readonly DependencyProperty CaptionProperty = DependencyProperty.Register(nameof(Caption), typeof(string), typeof(TrackCombo), new PropertyMetadata(""));
    public static readonly DependencyProperty GlyphProperty = DependencyProperty.Register(nameof(Glyph), typeof(string), typeof(TrackCombo), new PropertyMetadata(""));
    public static readonly DependencyProperty DisplayProperty = DependencyProperty.Register(nameof(Display), typeof(string), typeof(TrackCombo), new PropertyMetadata(""));

    public string Caption { get => (string)GetValue(CaptionProperty); set => SetValue(CaptionProperty, value); }
    public string Glyph { get => (string)GetValue(GlyphProperty); set => SetValue(GlyphProperty, value); }
    public string Display { get => (string)GetValue(DisplayProperty); set => SetValue(DisplayProperty, value); }

    public TrackCombo() => SetResourceReference(StyleProperty, "TrackComboStyle");
}
