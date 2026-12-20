using System.Globalization;

namespace KOFFi.Core.Services;

public static class ByteSizeFormatter
{
    private static readonly string[] Units = ["Б", "КБ", "МБ", "ГБ", "ТБ"];

    public static string FormatFileSize(long bytes)
    {
        if (bytes <= 0) return "";
        return FormatDecimal(bytes);
    }

    public static string FormatDecimal(long bytes)
    {
        if (bytes < 0) bytes = 0;
        double value = bytes;
        int unit = 0;
        while (value >= 1000.0 && unit < Units.Length - 1)
        {
            value /= 1000.0;
            unit++;
        }

        string fmt = unit == 0 ? "0" : (value >= 100 ? "0" : "0.#");
        return $"{value.ToString(fmt, CultureInfo.GetCultureInfo("ru-RU"))} {Units[unit]}";
    }
}
