// GroupTree.cpp : implementation file
//

#include "stdafx.h"
#include "cp_main.h"
#include "GroupTree.h"
#include "ActionEnums.h"

#ifdef _DEBUG
#define new DEBUG_NEW
#undef THIS_FILE
static char THIS_FILE[] = __FILE__;
#endif

/////////////////////////////////////////////////////////////////////////////
// CGroupTree

CGroupTree::CGroupTree()
{
	m_bHide = true;
	m_selectedFolderID = -1;
	m_bSendAllready = false;
	m_showRightClickMenu = false;	
}

CGroupTree::~CGroupTree()
{
}


BEGIN_MESSAGE_MAP(CGroupTree, CTreeCtrl)
	//{{AFX_MSG_MAP(CGroupTree)
	ON_WM_CREATE()
	ON_NOTIFY_REFLECT(TVN_SELCHANGED, OnSelchanged)
	ON_NOTIFY_REFLECT(NM_RCLICK, OnRclickQuickPaste)
	ON_WM_KILLFOCUS()
	ON_WM_ACTIVATE()
	ON_NOTIFY_REFLECT(NM_DBLCLK, OnDblclk)
	ON_NOTIFY_REFLECT(TVN_KEYDOWN, OnKeydown)
	ON_WM_RBUTTONDOWN()
	ON_WM_LBUTTONDOWN()
	ON_NOTIFY_REFLECT(NM_CUSTOMDRAW, OnCustomDraw)
	ON_WM_NCCALCSIZE()
	ON_WM_NCPAINT()
	ON_WM_WINDOWPOSCHANGED()
	ON_MESSAGE(WM_DPICHANGED, OnDpiChanged)
	//}}AFX_MSG_MAP
	ON_COMMAND(ID_MENU_NEWGROUP32896, &CGroupTree::OnMenuNewgroup32896)
	ON_COMMAND(ID_MENU_DELETEGROUP, &CGroupTree::OnMenuDeletegroup)
	ON_COMMAND(ID_MENU_PROPERTIES32898, &CGroupTree::OnMenuProperties32898)
	ON_UPDATE_COMMAND_UI(ID_MENU_NEWGROUP32896, &CGroupTree::OnUpdateMenuNewgroup32896)
	ON_UPDATE_COMMAND_UI(ID_MENU_DELETEGROUP, &CGroupTree::OnUpdateMenuDeletegroup)
	ON_UPDATE_COMMAND_UI(ID_MENU_PROPERTIES32898, &CGroupTree::OnUpdateMenuProperties32898)
	ON_WM_INITMENUPOPUP() 
END_MESSAGE_MAP()


/////////////////////////////////////////////////////////////////////////////
// CGroupTree message handlers

BOOL CGroupTree::Create(LPCTSTR lpszClassName, LPCTSTR lpszWindowName, DWORD dwStyle, const RECT& rect, CWnd* pParentWnd, UINT nID, CCreateContext* pContext) 
{
	// TODO: Add your specialized code here and/or call the base class
	
	return CWnd::Create(lpszClassName, lpszWindowName, dwStyle, rect, pParentWnd, nID, pContext);
}

int CGroupTree::OnCreate(LPCREATESTRUCT lpCreateStruct) 
{
	if (CTreeCtrl::OnCreate(lpCreateStruct) == -1)
		return -1;

	m_images.Create(18, 16, ILC_COLOR | ILC_MASK, 0, 1);

	m_bmClosedFolder.LoadBitmap(IDB_CLOSED_FOLDER);
	m_images.Add(&m_bmClosedFolder, RGB(255, 0, 0));

	m_bmOpenFolder.LoadBitmap(IDB_CLOSED_FOLDER);
	m_images.Add(&m_bmOpenFolder, RGB(255, 0, 0));
	

	SetImageList(&m_images, TVSIL_NORMAL);

	m_actions.AddAccel(ActionEnums::NEWGROUP, ACCEL_MAKEKEY(VK_F7, HOTKEYF_CONTROL));
	m_actions.AddAccel(ActionEnums::CLIP_PROPERTIES, ACCEL_MAKEKEY(VK_RETURN, HOTKEYF_ALT));
	m_actions.AddAccel(ActionEnums::DELETE_SELECTED, VK_DELETE);

	

	return 0;
}

void CGroupTree::SetQuickPasteFont(const LOGFONT& font, int dpi)
{
	if (!GetSafeHwnd())
		return;

	// Keep the caller's font and its DPI as an immutable baseline. The popup
	// can be placed on a different monitor from the Quick Paste window.
	m_panelFontSpec = font;
	m_panelFontSpecDpi = max(96, dpi);
	ApplyQuickPasteFont(GetDpiForWindow(m_hWnd));
}

void CGroupTree::ApplyQuickPasteFont(int dpi)
{
	dpi = max(96, dpi);
	LOGFONT font = m_panelFontSpec;
	font.lfHeight = MulDiv(font.lfHeight, dpi, m_panelFontSpecDpi);
	font.lfWidth = MulDiv(font.lfWidth, dpi, m_panelFontSpecDpi);
	CFont nextFont;
	if (!nextFont.CreateFontIndirect(&font))
		return;
	m_quickPastePanel = true;
	m_panelDpi = dpi;
	SetFont(&nextFont, FALSE);
	m_panelFont.DeleteObject();
	m_panelFont.Attach((HFONT)nextFont.Detach());

	// Keep native tree navigation and accessibility, while drawing modern rows.
	ModifyStyle(TVS_HASLINES | WS_BORDER, TVS_HASBUTTONS | TVS_LINESATROOT | TVS_SHOWSELALWAYS | TVS_FULLROWSELECT);
	ModifyStyleEx(WS_EX_CLIENTEDGE | WS_EX_STATICEDGE, 0);
	SetExtendedStyle(TVS_EX_DOUBLEBUFFER, TVS_EX_DOUBLEBUFFER);
	SetImageList(NULL, TVSIL_NORMAL);

	CClientDC dc(this);
	CFont* oldFont = dc.SelectObject(&m_panelFont);
	TEXTMETRIC metrics = {};
	dc.GetTextMetrics(&metrics);
	dc.SelectObject(oldFont);
	m_glyphSize = max(MulDiv(10, m_panelDpi, 96), min(metrics.tmHeight, MulDiv(16, m_panelDpi, 96)));
	m_folderSize = max(MulDiv(20, m_panelDpi, 96), min(metrics.tmHeight, MulDiv(28, m_panelDpi, 96)));
	// Reserve native icon space for hit testing and horizontal scrolling.
	// Item custom draw supplies the DPI-scaled folder instead of a bitmap.
	m_panelImages.DeleteImageList();
	if (m_panelImages.Create(m_folderSize + MulDiv(4, m_panelDpi, 96), m_folderSize, ILC_COLOR32 | ILC_MASK, 2, 1))
	{
		m_panelImages.SetImageCount(2);
		SetImageList(&m_panelImages, TVSIL_NORMAL);
	}
	SetIndent(max(MulDiv(24, m_panelDpi, 96), m_glyphSize + MulDiv(12, m_panelDpi, 96)));
	SetItemHeight(max(max(MulDiv(30, m_panelDpi, 96), metrics.tmHeight + MulDiv(12, m_panelDpi, 96)),
		m_folderSize + MulDiv(8, m_panelDpi, 96)));
	UpdateQuickPasteAppearance();
}

void CGroupTree::UpdateQuickPasteAppearance()
{
	if (!m_quickPastePanel)
		return;

	m_panelRadius = MulDiv(CGetSetOptions::m_quickPasteCornerRadius, m_panelDpi, 96);
	// The rectangular tree client stays inside the rounded inner frame.
	const int border = max(1, MulDiv(2, m_panelDpi, 96));
	m_panelInset = max(MulDiv(6, m_panelDpi, 96), (m_panelRadius + 2) / 3 + border);
	SetWindowPos(NULL, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
	UpdatePopupRegion();
	RedrawWindow(NULL, NULL, RDW_INVALIDATE | RDW_FRAME);
}

bool CGroupTree::CreatePopupRegion(CRgn& region, CSize size, int inset) const
{
	if (size.cx <= 2 * inset || size.cy <= 2 * inset)
		return region.CreateRectRgn(0, 0, 0, 0) != FALSE;

	const int radius = max(0, m_panelRadius - inset);
	if (radius == 0)
		return region.CreateRectRgn(inset, inset, size.cx - inset, size.cy - inset) != FALSE;

	return region.CreateRoundRectRgn(inset, inset, size.cx - inset + 1, size.cy - inset + 1, 2 * radius, 2 * radius) != FALSE;
}

void CGroupTree::UpdatePopupRegion()
{
	if (!m_quickPastePanel)
		return;

	CRect window;
	GetWindowRect(window);
	if (m_regionSize == window.Size() && m_regionRadius == m_panelRadius)
		return;

	CRgn region;
	if (m_panelRadius > 0 && !CreatePopupRegion(region, window.Size()))
		return;
	// SetWindowRgn can synchronously send WM_WINDOWPOSCHANGED. Publish the
	// cache first so that its handler cannot recursively apply this region.
	const CSize previousSize = m_regionSize;
	const int previousRadius = m_regionRadius;
	m_regionSize = window.Size();
	m_regionRadius = m_panelRadius;
	if (SetWindowRgn(m_panelRadius > 0 ? (HRGN)region.GetSafeHandle() : NULL, FALSE))
	{
		if (m_panelRadius > 0)
			region.Detach();
	}
	else
	{
		m_regionSize = previousSize;
		m_regionRadius = previousRadius;
	}
}

void CGroupTree::OnNcCalcSize(BOOL bCalcValidRects, NCCALCSIZE_PARAMS* lpncsp)
{
	if (!m_quickPastePanel)
	{
		CTreeCtrl::OnNcCalcSize(bCalcValidRects, lpncsp);
		return;
	}

	// Leave native scrollbar calculation in place, then add popup padding.
	CTreeCtrl::OnNcCalcSize(bCalcValidRects, lpncsp);
	CRect client(lpncsp->rgrc[0]);
	client.DeflateRect(min(m_panelInset, max(0, client.Width() / 2)),
		min(m_panelInset, max(0, client.Height() / 2)));
	lpncsp->rgrc[0] = client;
}

void CGroupTree::OnNcPaint()
{
	if (!m_quickPastePanel)
	{
		CTreeCtrl::OnNcPaint();
		return;
	}

	// Let the native control paint any scrollbars before drawing the frame.
	CTreeCtrl::OnNcPaint();
	CWindowDC dc(this);
	CRect window, client;
	GetWindowRect(window);
	GetClientRect(client);
	ClientToScreen(client);
	client.OffsetRect(-window.TopLeft());
	CRgn outer, inner;
	if (!CreatePopupRegion(outer, window.Size()) ||
		!CreatePopupRegion(inner, window.Size(), max(1, MulDiv(2, m_panelDpi, 96))))
		return;

	// Preserve native scrollbars, which lie between the client and frame.
	const DWORD style = GetStyle();
	if (style & WS_VSCROLL)
		client.right += GetSystemMetricsForDpi(SM_CXVSCROLL, m_panelDpi);
	if (style & WS_HSCROLL)
		client.bottom += GetSystemMetricsForDpi(SM_CYHSCROLL, m_panelDpi);
	dc.ExcludeClipRect(client);
	CBrush background(CGetSetOptions::m_Theme.GroupTreeBG());
	dc.FillRgn(&outer, &background);
	outer.CombineRgn(&outer, &inner, RGN_DIFF);
	CBrush border(CGetSetOptions::m_Theme.Border());
	dc.FillRgn(&outer, &border);
}

void CGroupTree::OnWindowPosChanged(WINDOWPOS* lpwndpos)
{
	CTreeCtrl::OnWindowPosChanged(lpwndpos);
	UpdatePopupRegion();
}

LRESULT CGroupTree::OnDpiChanged(WPARAM wParam, LPARAM lParam)
{
	if (!m_quickPastePanel)
		return Default();

	ApplyQuickPasteFont(HIWORD(wParam));
	const RECT* suggested = reinterpret_cast<const RECT*>(lParam);
	if (suggested)
		SetWindowPos(NULL, suggested->left, suggested->top,
			suggested->right - suggested->left, suggested->bottom - suggested->top,
			SWP_NOZORDER | SWP_NOACTIVATE);
	return 0;
}

CRect CGroupTree::GetFolderRect(HTREEITEM item)
{
	CRect text;
	if (!GetItemRect(item, text, TRUE))
		return CRect(0, 0, 0, 0);

	const int right = text.left - MulDiv(6, m_panelDpi, 96);
	const int top = text.CenterPoint().y - m_folderSize / 2;
	return CRect(right - m_folderSize, top, right, top + m_folderSize);
}

CRect CGroupTree::GetExpandButtonRect(HTREEITEM item)
{
	CRect row;
	if (!GetItemRect(item, row, TRUE))
		return CRect(0, 0, 0, 0);

	const CRect folder = GetFolderRect(item);
	const int right = folder.left - MulDiv(4, m_panelDpi, 96);
	return CRect(right - GetIndent(), row.top, right, row.bottom);
}

bool CGroupTree::IsExpandButton(CPoint point, HTREEITEM& item)
{
	UINT flags = 0;
	item = HitTest(point, &flags);
	return item && ItemHasChildren(item) && GetExpandButtonRect(item).PtInRect(point);
}

void CGroupTree::OnLButtonDown(UINT nFlags, CPoint point)
{
	HTREEITEM item = NULL;
	if (m_quickPastePanel && IsExpandButton(point, item))
	{
		SetFocus();
		Expand(item, TVE_TOGGLE);
		return;
	}
	CTreeCtrl::OnLButtonDown(nFlags, point);
}

void CGroupTree::OnCustomDraw(NMHDR* pNMHDR, LRESULT* pResult)
{
	*pResult = CDRF_DODEFAULT;
	if (!m_quickPastePanel)
		return;

	NMTVCUSTOMDRAW* draw = reinterpret_cast<NMTVCUSTOMDRAW*>(pNMHDR);
	if (draw->nmcd.dwDrawStage == CDDS_PREPAINT)
	{
		*pResult = CDRF_NOTIFYITEMDRAW;
		return;
	}
	if (draw->nmcd.dwDrawStage != CDDS_ITEMPREPAINT)
		return;

	CDC* dc = CDC::FromHandle(draw->nmcd.hdc);
	const int saved = dc->SaveDC();
	HTREEITEM item = reinterpret_cast<HTREEITEM>(draw->nmcd.dwItemSpec);
	const bool selected = (draw->nmcd.uItemState & CDIS_SELECTED) != 0;
	CRect client;
	GetClientRect(client);
	CRect row(draw->nmcd.rc);
	row.left = client.left;
	row.right = client.right;
	dc->FillSolidRect(row, CGetSetOptions::m_Theme.GroupTreeBG());
	COLORREF color = CGetSetOptions::m_Theme.GroupTreeText();
	if (selected)
	{
		row.DeflateRect(0, MulDiv(1, m_panelDpi, 96));
		CBrush selectedBrush(CGetSetOptions::m_Theme.ListBoxSelectedBG());
		dc->SelectObject(&selectedBrush);
		dc->SelectStockObject(NULL_PEN);
		dc->RoundRect(row, CPoint(MulDiv(8, m_panelDpi, 96), MulDiv(8, m_panelDpi, 96)));
		color = CGetSetOptions::m_Theme.ListBoxSelectedText();
		dc->SelectStockObject(NULL_BRUSH);
	}

	CRect text;
	if (GetItemRect(item, text, TRUE))
	{
		{
			Gdiplus::Graphics graphics(dc->m_hDC);
			graphics.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
			Gdiplus::Pen pen(Gdiplus::Color(255, GetRValue(color), GetGValue(color), GetBValue(color)), 2.0f * m_panelDpi / 96);
			pen.SetLineJoin(Gdiplus::LineJoinRound);
			const CRect folder = GetFolderRect(item);
			const float unit = m_folderSize / 20.0f;
			const float left = static_cast<float>(folder.left);
			const float top = static_cast<float>(folder.top);
			Gdiplus::PointF outline[] = {
				{left + 2 * unit, top + 5 * unit}, {left + 2 * unit, top + 3 * unit},
				{left + 8 * unit, top + 3 * unit}, {left + 10 * unit, top + 6 * unit},
				{left + 18 * unit, top + 6 * unit}, {left + 18 * unit, top + 17 * unit},
				{left + 2 * unit, top + 17 * unit}, {left + 2 * unit, top + 5 * unit}
			};
			graphics.DrawLines(&pen, outline, _countof(outline));
			graphics.DrawLine(&pen, left + 2 * unit, top + 7 * unit, left + 18 * unit, top + 7 * unit);
			if (ItemHasChildren(item))
			{
				const CRect button = GetExpandButtonRect(item);
				const float x = static_cast<float>(button.CenterPoint().x);
				const float y = static_cast<float>(button.CenterPoint().y);
				const float half = m_glyphSize / 2.0f;
				Gdiplus::PointF points[3];
				if (GetItemState(item, TVIS_EXPANDED) & TVIS_EXPANDED)
				{
					points[0] = Gdiplus::PointF(x - half, y - half / 2);
					points[1] = Gdiplus::PointF(x, y + half / 2);
					points[2] = Gdiplus::PointF(x + half, y - half / 2);
				}
				else
				{
					points[0] = Gdiplus::PointF(x - half / 2, y - half);
					points[1] = Gdiplus::PointF(x + half / 2, y);
					points[2] = Gdiplus::PointF(x - half / 2, y + half);
				}
				graphics.DrawLines(&pen, points, 3);
			}
		}
		text.right = client.right - MulDiv(4, m_panelDpi, 96);
		dc->SelectObject(&m_panelFont);
		dc->SetBkMode(TRANSPARENT);
		dc->SetTextColor(color);
		CString label = GetItemText(item);
		dc->DrawText(label, text, DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS);
	}
	dc->RestoreDC(saved);
	*pResult = CDRF_SKIPDEFAULT;
}

BOOL CGroupTree::PreTranslateMessage(MSG *pMsg)
{
	if(CheckActions(pMsg))
	{
		return TRUE;
	}

	return CTreeCtrl::PreTranslateMessage(pMsg);
}

bool CGroupTree::CheckActions(MSG * pMsg) 
{
	bool ret = false;
	CAccel a;

	if (m_actions.OnMsg(pMsg, a))
	{
		ret = DoAction(a.Cmd);
	}   

	return ret;
}

bool CGroupTree::DoAction(DWORD actionId)
{
	bool ret = false;

	switch (actionId)
	{
	case ActionEnums::NEWGROUP:
		ret = DoActionNewGroup();
		break;
	case ActionEnums::DELETE_SELECTED:
		ret = DoActionDeleteSelected();
		break;
	case ActionEnums::CLIP_PROPERTIES:
		ret = DoActionClipProperties();
		break;
	}

	return ret;
}

bool CGroupTree::DoActionNewGroup()
{
	HTREEITEM hItem = GetSelectedItem();
	if (hItem)
	{
		int id = (int) GetItemData(hItem);
		::PostMessage(m_NotificationWnd, NM_NEW_GROUP, id, 0);	
		return true;
	}

	return false;
}

bool CGroupTree::DoActionDeleteSelected()
{
	HTREEITEM hItem = GetSelectedItem();
	if (hItem)
	{
		int id = (int) GetItemData(hItem);
		if (id >= 0)
		{
			::PostMessage(m_NotificationWnd, NM_DELETE_ID, id, 0);
			return true;
		}
	}

	return false;
}

bool CGroupTree::DoActionClipProperties()
{
	HTREEITEM hItem = GetSelectedItem();
	if (hItem)
	{
		int id = (int) GetItemData(hItem);
		if (id >= 0)
		{
			::PostMessage(m_NotificationWnd, NM_SHOW_PROPERTIES, id, 0);
			return true;
		}
	}
	return false;
}

void CGroupTree::FillTree()
{	
	const bool suspendRedraw = m_quickPastePanel && IsWindowVisible();
	if (suspendRedraw)
		SetRedraw(FALSE);
	this->SetBkColor(CGetSetOptions::m_Theme.GroupTreeBG());
	this->SetTextColor(CGetSetOptions::m_Theme.GroupTreeText());

	DeleteAllItems();
	m_bSendAllready = false;

	HTREEITEM hItem = InsertItem(_T("-No Group-"), TVI_ROOT);
	if (m_quickPastePanel)
		SetItemImage(hItem, 0, 1);
	SetItemData(hItem, -1);

	SetItemState(hItem, TVIS_EXPANDED, TVIS_EXPANDED);

	if(m_selectedFolderID < 0)
		SelectItem(hItem);
	
	FillTree(-1, hItem);
	if (m_quickPastePanel)
	{
		if (suspendRedraw)
			SetRedraw(TRUE);
		UpdateQuickPasteAppearance();
	}
}


void CGroupTree::FillTree(int parentID, HTREEITEM hParent)
{	
	try
	{
		CppSQLite3Query q = theApp.m_db.execQueryEx(_T("SELECT lID, mText FROM Main WHERE bIsGroup = 1 AND lParentID = %d"), parentID);
			
		if(q.eof() == false)
		{
			HTREEITEM hItem;

			while(!q.eof())
			{
				if(q.getIntField(_T("lID")) == m_selectedFolderID)
				{
					hItem = InsertItem(q.getStringField(_T("mText")), 1, 1, hParent);
					SelectItem(hItem);
				}
				else
				{				
					hItem = InsertItem(q.getStringField(_T("mText")), 0, 0, hParent);
				}

				SetItemData(hItem, q.getIntField(_T("lID")));
				
				FillTree(q.getIntField(_T("lID")), hItem);

				q.nextRow();
			}
		}
	}		
	CATCH_SQLITE_EXCEPTION	
}

void CGroupTree::OnSelchanged(NMHDR* pNMHDR, LRESULT* pResult) 
{
	NM_TREEVIEW* pNMTreeView = (NM_TREEVIEW*)pNMHDR;
	// TODO: Add your control notification handler code here
	
//	if(m_bHide == true)
//	{	
//		::SendMessage(m_NotificationWnd, NM_GROUP_TREE_MESSAGE, GetItemData(pNMTreeView->itemNew.hItem), 0);
//	}
	
	//*pResult = 0;
}

void CGroupTree::OnKillFocus(CWnd* pNewWnd) 
{
	CTreeCtrl::OnKillFocus(pNewWnd);
}

void CGroupTree::OnActivate(UINT nState, CWnd* pWndOther, BOOL bMinimized) 
{
	CTreeCtrl::OnActivate(nState, pWndOther, bMinimized);
	
	if(m_bHide)
	{
		if (nState == WA_INACTIVE)
		{		
			SendToParent(-1);
		}
	}
}

void CGroupTree::OnDblclk(NMHDR* pNMHDR, LRESULT* pResult) 
{
	if (m_quickPastePanel)
	{
		CPoint point;
		GetCursorPos(&point);
		ScreenToClient(&point);
		HTREEITEM item = NULL;
		if (IsExpandButton(point, item))
		{
			*pResult = 1;
			return;
		}
	}
	HTREEITEM hItem =  GetNextItem(TVI_ROOT, TVGN_CARET);
	if(hItem)
		SendToParent((int)GetItemData(hItem));
			
	*pResult = 1;
}

int CGroupTree::GetSelectedTree()
{
	HTREEITEM hItem =  GetNextItem(TVI_ROOT, TVGN_CARET);
	if(hItem)
		return (int)GetItemData(hItem);

	return -1;
}

void CGroupTree::OnKeydown(NMHDR* pNMHDR, LRESULT* pResult) 
{
	TV_KEYDOWN* pTVKeyDown = (TV_KEYDOWN*)pNMHDR;
	
	switch(pTVKeyDown->wVKey)
	{
	case VK_RETURN:
	{	
		HTREEITEM hItem =  GetNextItem(TVI_ROOT, TVGN_CARET);
		if(hItem)
			SendToParent((int)GetItemData(hItem));
		
		break;
	}
	case VK_ESCAPE:
	{	
		SendToParent(-1);
		break;
	}	
	}
	
	*pResult = 1;
}


void CGroupTree::SendToParent(int parentId)
{
	if(m_bSendAllready == false)
	{
		m_bSendAllready = true;
		::PostMessage(m_NotificationWnd, NM_GROUP_TREE_MESSAGE, parentId, 0);
	}
}

bool CGroupTree::AddNode(CString csText, int id)
{
	HTREEITEM hItem;

	HTREEITEM hParent =  GetNextItem(TVI_ROOT, TVGN_CARET);
	if(hParent == NULL)
		return false;
		
	hItem = InsertItem(csText, 1, 1, hParent);
	SelectItem(hItem);

	SetItemData(hItem, id);

	return true;
}

void CGroupTree::OnRButtonDown(UINT nFlags, CPoint point)
{
	UINT nHitFlags = 0;
	HTREEITEM hClickedItem = HitTest(point, &nHitFlags);

	if (nHitFlags&TVHT_ONITEM)
		if (GetSelectedCount() < 2)
			SelectItem(hClickedItem);

	CTreeCtrl::OnRButtonDown(nFlags, point);
}

UINT CGroupTree::GetSelectedCount() const
{
	// Only visible items should be selected!
	UINT uCount = 0;
	for (HTREEITEM hItem = GetRootItem(); hItem != NULL; hItem = GetNextVisibleItem(hItem))
		if (GetItemState(hItem, TVIS_SELECTED) & TVIS_SELECTED)
			uCount++;

	return uCount;
}

void CGroupTree::OnRclickQuickPaste(NMHDR *pNMHDR, LRESULT *pResult)
{
	if (m_showRightClickMenu == false)
	{
		*pResult = 0;
		return;
	}
	POINT pp;
	CMenu cmPopUp;
	CMenu *cmSubMenu = NULL;

	GetCursorPos(&pp);
	if (cmPopUp.LoadMenu(IDR_MENU_GROUPS) != 0)
	{
		cmSubMenu = cmPopUp.GetSubMenu(0);
		if (!cmSubMenu)
		{
			return;
		}

		theApp.m_Language.UpdateGroupsRightClickMenu(cmSubMenu);
		
		cmSubMenu->TrackPopupMenu(TPM_LEFTALIGN | TPM_TOPALIGN | TPM_RIGHTBUTTON, pp.x, pp.y, this, NULL);
	}

	*pResult = 0;
}

void CGroupTree::OnMenuNewgroup32896()
{
	DoAction(ActionEnums::NEWGROUP);
}


void CGroupTree::OnMenuDeletegroup()
{
	DoAction(ActionEnums::DELETE_SELECTED);
}

void CGroupTree::OnMenuProperties32898()
{
	DoAction(ActionEnums::CLIP_PROPERTIES);
}

void CGroupTree::OnUpdateMenuNewgroup32896(CCmdUI *pCmdUI)
{
	UpdateMenuShortCut(pCmdUI, ActionEnums::NEWGROUP);
}

void CGroupTree::OnUpdateMenuDeletegroup(CCmdUI *pCmdUI)
{
	UpdateMenuShortCut(pCmdUI, ActionEnums::DELETE_SELECTED);	
}

void CGroupTree::OnUpdateMenuProperties32898(CCmdUI *pCmdUI)
{
	UpdateMenuShortCut(pCmdUI, ActionEnums::CLIP_PROPERTIES);	
}

void CGroupTree::UpdateMenuShortCut(CCmdUI *pCmdUI, DWORD action)
{
	if(pCmdUI == NULL ||
		pCmdUI->m_pMenu == NULL)
	{
		return;
	}

	CString cs;
	pCmdUI->m_pMenu->GetMenuString(pCmdUI->m_nID, cs, MF_BYCOMMAND);
	CString shortcutText = m_actions.GetCmdKeyText(action);
	if(shortcutText != _T("") &&
		cs.Find("\t" + shortcutText) < 0)
	{
		cs += "\t";
		cs += shortcutText;
		pCmdUI->SetText(cs);
	}
}

void CGroupTree::OnInitMenuPopup(CMenu *pPopupMenu, UINT nIndex,BOOL bSysMenu)
{
	OnInitMenuPopupEx(pPopupMenu, nIndex, bSysMenu, this);
}