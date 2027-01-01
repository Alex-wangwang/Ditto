#pragma once

#include "tinyxml\Tinyxml.h"
#include "tinyxml\tinystr.h"

// Stable order shared by the cached user overrides and the advanced color editor.
enum class UiColor
{
	ClipPasted,
	SearchMatch,
	SearchFocusBorder,
	SelectedBG,
	SelectedText,
	InactiveSelectedBG,
	InactiveSelectedText,
	IndexDivider,
	ScrollThumb,
	ScrollThumbHover,
	ScrollTrack,
	StarIcon,
	StickyIcon,
	ShortcutIcon,
	GroupIcon,
	InGroupIcon,
	PreviewBG,
	PreviewText,
	PreviewBorder,
	Count
};

class CTheme
{
public:
	CTheme(void);
	~CTheme(void);

	COLORREF GetUiColor(UiColor color) const;
	COLORREF GetUiColorDefault(UiColor color) const;

	bool Load(CString csTheme, bool bHeaderOnly = false, bool bCheckLastWriteTime = false);	

	COLORREF CaptionLeft() const { return m_CaptionLeft; }
	COLORREF CaptionRight() const { return m_CaptionRight; }
	COLORREF Border() const { return m_Border; }
	COLORREF BorderTopMost() const { return m_BorderTopMost; }
	COLORREF BorderNotConnected() const { return m_BorderNotConnected; }
	COLORREF CaptionLeftTopMost() const { return m_CaptionLeftTopMost; }
	COLORREF CaptionRightTopMost() const { return m_CaptionRightTopMost; }
	COLORREF CaptionLeftNotConnected() const { return m_CaptionLeftNotConnected; }
	COLORREF CaptionRightNotConnected() const { return m_CaptionRightNotConnected; }
	COLORREF CaptionTextColor() const { return m_CaptionTextColor; }
	
	COLORREF ListBoxOddRowsBG() const { return m_ListBoxOddRowsBG; }
	COLORREF ListBoxEvenRowsBG() const { return m_ListBoxEvenRowsBG; }
	COLORREF ListBoxOddRowsText() const { return m_ListBoxOddRowsText; }
	COLORREF ListBoxEvenRowsText() const { return m_ListBoxEvenRowsText; }
	COLORREF ListBoxSelectedBG() const { return GetUiColor(UiColor::SelectedBG); }
	COLORREF ListBoxSelectedNoFocusBG() const { return GetUiColor(UiColor::InactiveSelectedBG); }
	COLORREF ListBoxSelectedText() const { return GetUiColor(UiColor::SelectedText); }
	COLORREF ListBoxSelectedNoFocusText() const { return GetUiColor(UiColor::InactiveSelectedText); }
	COLORREF ClipPastedColor() const { return GetUiColor(UiColor::ClipPasted); }

	COLORREF ListSmallQuickPasteIndexColor() const { return GetUiColor(UiColor::IndexDivider); }
	COLORREF MainWindowBG() const { return m_mainWindowBG; }
	COLORREF SearchTextBoxFocusBG() const { return m_searchTextBoxFocusBG; }
	COLORREF SearchTextBoxFocusText() const { return m_searchTextBoxFocusText; }
	COLORREF SearchTextBoxFocusBorder() const { return GetUiColor(UiColor::SearchFocusBorder); }
	COLORREF SearchTextHighlight() const { return GetUiColor(UiColor::SearchMatch); }

	COLORREF GroupTreeBG() const { return m_groupTreeBG; }
	COLORREF GroupTreeText() const { return m_groupTreeText; }

	int GetCaptionSize() const { return m_captionSize; }
	int GetCaptionFontSize() const { return m_captionFontSize; }

	COLORREF DescriptionWindowBG() const { return GetUiColor(UiColor::PreviewBG); }
	COLORREF DescriptionWindowText() const { return GetUiColor(UiColor::PreviewText); }
	COLORREF DescriptionWindowBorder() const { return GetUiColor(UiColor::PreviewBorder); }

	// Modern scrollbar colors
	COLORREF ScrollBarThumb() const { return GetUiColor(UiColor::ScrollThumb); }
	COLORREF ScrollBarThumbHover() const { return GetUiColor(UiColor::ScrollThumbHover); }
	COLORREF ScrollBarTrack() const { return GetUiColor(UiColor::ScrollTrack); }

	CString Notes() const { return m_csNotes; }
	CString Author() const { return m_csAuthor; }
	long FileVersion() const { return m_lFileVersion; }

	CString LastError() const { return m_csLastError; }

protected:
	bool LoadElement(TiXmlElement *pParent, CStringA csNode, COLORREF &Color, int &intValue);

	bool LoadInt(TiXmlElement *pParent, CStringA csNode, int &intValue);
	bool LoadColor(TiXmlElement *pParent, CStringA csNode, COLORREF &Color);
	void LoadWindowsAccentColor();

protected:
	COLORREF m_CaptionLeft;
	COLORREF m_CaptionRight;
	COLORREF m_CaptionLeftTopMost;
	COLORREF m_CaptionRightTopMost;
	COLORREF m_CaptionLeftNotConnected;
	COLORREF m_CaptionRightNotConnected;
	COLORREF m_CaptionTextColor;

	COLORREF m_ListBoxOddRowsBG;
	COLORREF m_ListBoxEvenRowsBG;
	COLORREF m_ListBoxOddRowsText;
	COLORREF m_ListBoxEvenRowsText;
	COLORREF m_ListBoxSelectedBG;
	COLORREF m_ListBoxSelectedNoFocusBG;
	COLORREF m_ListBoxSelectedText;
	COLORREF m_ListBoxSelectedNoFocusText;	
	COLORREF m_clipPastedColor;
	COLORREF m_listSmallQuickPasteIndexColor;
	COLORREF m_mainWindowBG;
	COLORREF m_Border;
	COLORREF m_BorderTopMost;
	COLORREF m_BorderNotConnected;
	COLORREF m_searchTextBoxFocusBG;
	COLORREF m_searchTextBoxFocusText;
	COLORREF m_searchTextBoxFocusBorder;
	COLORREF m_searchTextHighlight;

	COLORREF m_groupTreeBG;
	COLORREF m_groupTreeText;

	COLORREF m_descriptionWindowBG;
	COLORREF m_descriptionWindowText;

	// Modern scrollbar colors
	COLORREF m_scrollBarThumb;
	COLORREF m_scrollBarThumbHover;
	COLORREF m_scrollBarTrack;

	int m_captionSize;
	int m_captionFontSize;

	CString m_csLastError;
	long m_lFileVersion;
	CString m_csAuthor;
	CString m_csNotes;

	__int64 m_LastWriteTime;
	CString m_lastTheme;

	void LoadDefaults();
};
