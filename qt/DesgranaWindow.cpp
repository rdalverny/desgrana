// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
#include "DesgranaWindow.hpp"
#include "Preferences.hpp"
#include "SplitWorker.hpp"
#include "include/desgrana_bridge.h"

#include <QApplication>
#include <QCloseEvent>
#include <cstring>
#include <QDateTime>
#include <QDesktopServices>
#include <QDir>
#include <QDragEnterEvent>
#include <QDragLeaveEvent>
#include <QDropEvent>
#include <QFileDialog>
#include <QFileInfo>
#include <QFrame>
#include <QHBoxLayout>
#include <QIcon>
#include <QLabel>
#include <QLineEdit>
#include <QLocale>
#include <QMenuBar>
#include <QMessageBox>
#include <QMimeData>
#include <QPainter>
#include <QPixmap>
#include <QProcess>
#include <QProgressBar>
#include <QRegularExpression>
#include <QPushButton>
#include <QScrollArea>
#include <QStandardPaths>
#include <QStorageInfo>
#include <QStyle>
#include <QThread>
#include <QVBoxLayout>
#include <map>
#include <vector>

// ---------------------------------------------------------------------------
// Palette-aware stylesheet helpers
// ---------------------------------------------------------------------------

static QString paletteRgba(const QColor &c) {
    return QString("rgba(%1,%2,%3,%4)")
        .arg(c.red()).arg(c.green()).arg(c.blue())
        .arg(qRound(c.alphaF() * 255));
}

static QString dropZoneIdleStyle(const QPalette &pal) {
    QColor b = pal.color(QPalette::PlaceholderText);
    b.setAlphaF(0.30);
    return QString("QFrame#dropZone { border: 2px dashed %1; border-radius: 12px; }")
        .arg(paletteRgba(b));
}

// Same rule as sessionFolderName in Core: "Live at Paris" -> "Live_at_Paris".
static QString sessionFolderName(QString name) {
    static const QRegularExpression unsafe(R"([/\\:*?"<>|\x00-\x1f\x7f])");
    static const QRegularExpression spaces(R"(\s+)");
    return name.remove(unsafe).trimmed().replace(spaces, "_");
}

// Same as formatDuration in the macOS app: "43 min 33 s", "1 h 02 min 05 s", "12 s".
static QString formatDuration(double seconds) {
    const int total = qRound(seconds);
    const int h = total / 3600;
    const int m = total % 3600 / 60;
    const int s = total % 60;
    if (h > 0) {
        return QString("%1 h %2 min %3 s").arg(h).arg(m, 2, 10, QChar('0')).arg(s, 2, 10, QChar('0'));
    }
    return m > 0 ? QString("%1 min %2 s").arg(m).arg(s) : QString("%1 s").arg(s);
}

static QString plural(int count, const QString &noun) {
    return QString("%1 %2%3").arg(count).arg(noun).arg(count == 1 ? "" : "s");
}

// Snapshot track colors are 0xRRGGBB; uncolored tracks get a neutral dot.
static const char *kNoColorDot = "#9E9E9E";
static const int kDotDiameter = 8;          // px
static const int kStereoDotGap = 1;         // px between the two dots of a pair
static const int kMonoDots = 1;
static const int kStereoDots = 2;
static const int kTrackRowMarginV = 2;      // px, above and below each track row
static const int kVisibleTrackRows = 10;
static const char *kWarningColor = "#FF9500";

// Painted rather than drawn as a glyph: glyph metrics differ per OS font.
static QPixmap channelDots(const QColor &color, int count, qreal dpr) {
    const int width = count * kDotDiameter + (count - 1) * kStereoDotGap;
    QPixmap pixmap(QSize(width, kDotDiameter) * dpr);
    pixmap.setDevicePixelRatio(dpr);
    pixmap.fill(Qt::transparent);

    QPainter painter(&pixmap);
    painter.setRenderHint(QPainter::Antialiasing);
    painter.setPen(Qt::NoPen);
    painter.setBrush(color);
    for (int i = 0; i < count; ++i) {
        painter.drawEllipse(i * (kDotDiameter + kStereoDotGap), 0, kDotDiameter, kDotDiameter);
    }
    return pixmap;
}

// Hidden files such as .DS_Store don't count.
static bool isOccupied(const QString &dir) {
    const QStringList entries = QDir(dir).entryList(QDir::AllEntries | QDir::NoDotAndDotDot);
    for (const QString &name : entries) {
        if (!name.startsWith('.')) {
            return true;
        }
    }
    return false;
}

static QString dropZoneErrorStyle() {
    return "QFrame#dropZone { border: 2px dashed #FF3B30; border-radius: 12px; }";
}

static QString dropZoneTargetedStyle(const QPalette &pal) {
    QColor border = pal.color(QPalette::Highlight);
    QColor fill   = border;
    fill.setAlphaF(0.08);
    return QString(
        "QFrame#dropZone { border: 2px dashed %1; border-radius: 12px;"
        "                  background: %2; }")
        .arg(border.name(), paletteRgba(fill));
}

// ---------------------------------------------------------------------------
// DAW detection and launch
// ---------------------------------------------------------------------------

namespace {

constexpr int kPathMax = 4096;

struct DawTarget {
    QString name;  // shown on the button
    int     kind;  // desgrana_daw_kind
    QString exe;   // resolved executable path
};

// DAWs found on PATH. Each entry lists candidate binary names (version-suffixed
// first); the first hit wins. Mirrors the macOS DAW list (Ardour/Reaper/Audacity).
std::vector<DawTarget> detectDaws() {
    struct Candidate {
        const char *name;
        int         kind;
        std::vector<const char *> bins;
    };
    const std::vector<Candidate> candidates = {
        {"Ardour",   DESGRANA_DAW_ARDOUR,   {"ardour8", "ardour7", "ardour6", "ardour", "Ardour"}},
        {"Reaper",   DESGRANA_DAW_REAPER,   {"reaper", "Reaper"}},
        {"Audacity", DESGRANA_DAW_AUDACITY, {"audacity", "Audacity"}},
    };

    std::vector<DawTarget> found;
    for (const auto &c : candidates) {
        for (const char *bin : c.bins) {
            const QString path = QStandardPaths::findExecutable(QString::fromLatin1(bin));
            if (!path.isEmpty()) {
                found.push_back({QString::fromLatin1(c.name), c.kind, path});
                break;
            }
        }
    }
    return found;
}

// Ardour opens a moved session only when its files sit in the session's media folder:
// confirm the copy, and the removal of whatever else is in that folder.
bool prepareArdour(desgrana_session *session, QWidget *parent) {
    const int32_t conflicts = desgrana_session_ardour_conflicts(session);
    const qint64 bytes = desgrana_session_ardour_copy_bytes(session);
    if (conflicts == 0 && bytes == 0) return true;

    QString text;
    if (conflicts > 0) {
        text = QString("The output folder's \"interchange\" folder holds %1 item(s) that are "
                       "not from this extraction. Replace deletes them.\n\n").arg(conflicts);
    }
    if (bytes > 0) {
        text += QString("Ardour needs its own copy of the extracted files (%1), inside the output "
                        "folder, to keep the session working if the folder moves.")
                    .arg(QLocale().formattedDataSize(bytes));
    }

    QMessageBox box(QMessageBox::Question, "Open in Ardour", text, QMessageBox::Cancel, parent);
    QPushButton *accept = box.addButton(conflicts > 0 ? "Replace and Open" : "Copy and Open",
                                        QMessageBox::AcceptRole);
    // Deleting is the user's explicit choice, never the default.
    if (conflicts > 0) {
        box.setDefaultButton(QMessageBox::Cancel);
    } else {
        box.setDefaultButton(accept);
    }
    box.exec();
    if (box.clickedButton() != accept) return false;
    if (conflicts == 0) return true;

    char err[512] = {};
    if (desgrana_session_remove_ardour_conflicts(session, err, sizeof(err)) != 0) {
        QMessageBox::warning(parent, "Open in Ardour",
            QString("Could not delete:\n%1").arg(QString::fromUtf8(err)));
        return false;
    }
    return true;
}

// Generate the session file for the last extraction, launch the DAW on it, then quit:
// the workflow ends there. The export runs off the UI thread (Ardour copies files).
void launchDaw(int kind, const QString &exe, std::shared_ptr<desgrana_session> session,
               QWidget *parent) {
    if (kind == DESGRANA_DAW_ARDOUR && !prepareArdour(session.get(), parent)) return;

    struct Export {
        int32_t rc = 0;
        char    path[kPathMax] = {};
        char    err[512] = {};
    };
    auto result = std::make_shared<Export>();

    parent->setEnabled(false);
    QThread *thread = QThread::create([session, kind, result] {
        result->rc = desgrana_session_export_daw(session.get(), kind,
            result->path, sizeof(result->path), result->err, sizeof(result->err));
    });
    QObject::connect(thread, &QThread::finished, parent, [thread, result, exe, parent] {
        thread->deleteLater();
        parent->setEnabled(true);

        if (result->rc != 0) {
            QMessageBox::warning(parent, "Open in DAW",
                QString("Could not generate the session file:\n%1").arg(QString::fromUtf8(result->err)));
            return;
        }

        if (!QProcess::startDetached(exe, QStringList{QString::fromUtf8(result->path)})) {
            QMessageBox::warning(parent, "Open in DAW", QString("Could not launch:\n%1").arg(exe));
            return;
        }

        QApplication::quit();
    });
    thread->start();
}

} // namespace

// ---------------------------------------------------------------------------
// DesgranaWindow
// ---------------------------------------------------------------------------

DesgranaWindow::DesgranaWindow(QWidget *parent) : QWidget(parent) {
    setWindowTitle("Desgrana");
    setMinimumWidth(480);
    setAcceptDrops(true);

    buildIdlePage();
    buildReadyPage();
    buildSplittingPage();
    buildDonePage();

    m_updateLabel = new QLabel(this);
    m_updateLabel->setAlignment(Qt::AlignCenter);
    m_updateLabel->setOpenExternalLinks(true);
    m_updateLabel->setVisible(false);
    m_updateLabel->setContentsMargins(0, 0, 0, 8);
    {
        QFont f = m_updateLabel->font();
        f.setPixelSize(11);
        m_updateLabel->setFont(f);
    }

    auto *root = new QVBoxLayout(this);
    root->setContentsMargins(0, 0, 0, 0);
    root->setSpacing(0);
    root->setMenuBar(buildMenuBar());
    // Pages added directly - hidden widgets are excluded from QVBoxLayout's
    // sizeHint, so the window resizes to the visible page only.
    root->addWidget(m_idlePage);
    root->addWidget(m_readyPage);
    root->addWidget(m_splittingPage);
    root->addWidget(m_donePage);
    root->addWidget(m_updateLabel);

    m_readyPage->hide();
    m_splittingPage->hide();
    m_donePage->hide();

    showIdle();

    checkForUpdate();

    applyDynamicStyles();
}

// Windows convention: Tools > Options. Linux desktops: Edit > Preferences.
QMenuBar *DesgranaWindow::buildMenuBar() {
    auto *bar = new QMenuBar(this);

#ifdef Q_OS_WIN
    QMenu *menu = bar->addMenu("&Tools");
    QAction *prefs = menu->addAction("&Options\xe2\x80\xa6");
#else
    QMenu *menu = bar->addMenu("&Edit");
    QAction *prefs = menu->addAction("&Preferences\xe2\x80\xa6");
#endif
    prefs->setShortcut(QKeySequence::Preferences);
    connect(prefs, &QAction::triggered, this, &DesgranaWindow::openPreferences);

    return bar;
}

// ---------------------------------------------------------------------------
// Page builders
// ---------------------------------------------------------------------------

void DesgranaWindow::buildIdlePage() {
    m_idlePage = new QWidget;

    auto *iconLabel = new QLabel;
    const QIcon appIcon = QIcon::fromTheme("desgrana",
        QIcon::fromTheme("folder-open",
            qApp->style()->standardIcon(QStyle::SP_DirOpenIcon)));
    iconLabel->setPixmap(appIcon.pixmap(48, 48));
    iconLabel->setAlignment(Qt::AlignCenter);
    iconLabel->setStyleSheet("QLabel { border: none; background: transparent; }");

    auto *line1 = new QLabel("Drop a session folder here");
    line1->setAlignment(Qt::AlignCenter);
    line1->setStyleSheet("QLabel { border: none; }");
    {
        QFont f = line1->font();
        f.setPixelSize(20);
        line1->setFont(f);
    }

    auto *line2 = new QLabel("with .wav, .bin, .snap files");
    line2->setAlignment(Qt::AlignCenter);
    line2->setStyleSheet("QLabel { border: none; }");
    line2->setForegroundRole(QPalette::PlaceholderText);

    m_idleErrorLabel = new QLabel;
    m_idleErrorLabel->setAlignment(Qt::AlignCenter);
    m_idleErrorLabel->setWordWrap(true);
    m_idleErrorLabel->setStyleSheet("QLabel { color: #FF3B30; border: none; }");
    {
        QFont f = m_idleErrorLabel->font();
        f.setPixelSize(12);
        m_idleErrorLabel->setFont(f);
    }
    m_idleErrorLabel->setVisible(false);

    // Object name scopes the border stylesheet to this frame only,
    // preventing inheritance by child QLabel (which also derives from QFrame).
    // Stylesheet applied dynamically in applyDynamicStyles() to use QPalette colors.
    m_dropZoneFrame = new QFrame;
    m_dropZoneFrame->setObjectName("dropZone");
    // Clicking the drop zone opens a folder picker, as an alternative to drag-drop.
    // Make the child labels transparent to mouse events so clicks anywhere in the
    // zone reach the frame's event filter.
    m_dropZoneFrame->setCursor(Qt::PointingHandCursor);
    m_dropZoneFrame->installEventFilter(this);
    for (QLabel *l : {iconLabel, line1, line2, m_idleErrorLabel})
        l->setAttribute(Qt::WA_TransparentForMouseEvents);

    auto *dzLayout = new QVBoxLayout(m_dropZoneFrame);
    dzLayout->setAlignment(Qt::AlignCenter);
    dzLayout->setSpacing(8);
    dzLayout->setContentsMargins(24, 24, 24, 24);
    dzLayout->addWidget(iconLabel);
    dzLayout->addWidget(line1);
    dzLayout->addWidget(line2);
    dzLayout->addSpacing(8);
    dzLayout->addWidget(m_idleErrorLabel);

    auto *layout = new QVBoxLayout(m_idlePage);
    layout->setContentsMargins(20, 16, 20, 16);
    layout->setSpacing(0);
    layout->addWidget(m_dropZoneFrame);
    // No addStretch() - idle page must stay compact for dynamic window sizing.
}

void DesgranaWindow::buildReadyPage() {
    m_readyPage = new QWidget;

    // Top row: editable session name + clear button
    m_sessionNameEdit = new QLineEdit;
    m_sessionNameEdit->setPlaceholderText("Session name");
    {
        QFont f = m_sessionNameEdit->font();
        f.setPixelSize(17);
        f.setWeight(QFont::DemiBold);
        m_sessionNameEdit->setFont(f);
    }
    // Base stylesheet: no border; hover border applied dynamically in applyDynamicStyles().
    m_sessionNameEdit->setStyleSheet(
        "QLineEdit { border: none; background: transparent; padding: 2px 0; }");
    connect(m_sessionNameEdit, &QLineEdit::textChanged,
            this, &DesgranaWindow::onSessionNameChanged);

    auto *resetBtn = new QPushButton("Clear session");
    connect(resetBtn, &QPushButton::clicked, this, [this]() { showIdle(); });

    m_statusLabel = new QLabel;
    m_statusLabel->setForegroundRole(QPalette::PlaceholderText);
    m_statusLabel->setTextFormat(Qt::RichText);

    auto *titleCol = new QVBoxLayout;
    titleCol->setContentsMargins(0, 0, 0, 0);
    titleCol->setSpacing(2);
    titleCol->addWidget(m_sessionNameEdit);
    titleCol->addWidget(m_statusLabel);

    auto *topRow = new QHBoxLayout;
    topRow->setContentsMargins(0, 0, 0, 0);
    topRow->addLayout(titleCol, 1);
    topRow->addSpacing(8);
    topRow->addWidget(resetBtn, 0, Qt::AlignTop);

    // Snap hint - shown when no snap was found at session load
    m_snapHintLabel = new QLabel(
        "No snapshot \xe2\x80\x94 channel names will be numbered. "
        "Drop a .snap file anywhere to add one.");
    m_snapHintLabel->setForegroundRole(QPalette::PlaceholderText);
    m_snapHintLabel->setWordWrap(true);
    {
        QFont f = m_snapHintLabel->font();
        f.setPixelSize(11);
        m_snapHintLabel->setFont(f);
    }
    m_snapHintLabel->setVisible(false);

    m_snapSuggestLabel = new QLabel;
    m_snapSuggestLabel->setForegroundRole(QPalette::PlaceholderText);
    {
        QFont f = m_snapSuggestLabel->font();
        f.setPixelSize(11);
        m_snapSuggestLabel->setFont(f);
    }

    auto *useSnapBtn = new QPushButton("Use");
    connect(useSnapBtn, &QPushButton::clicked, this, [this]() { loadSnap(m_suggestedSnap); });

    auto *ignoreSnapBtn = new QPushButton("Ignore");
    connect(ignoreSnapBtn, &QPushButton::clicked, this, [this]() {
        m_suggestedSnap.clear();
        showSnapHint();
    });

    m_snapSuggestRow = new QWidget;
    auto *suggestRow = new QHBoxLayout(m_snapSuggestRow);
    suggestRow->setContentsMargins(0, 0, 0, 0);
    suggestRow->addWidget(m_snapSuggestLabel, 1);
    suggestRow->addWidget(useSnapBtn);
    suggestRow->addWidget(ignoreSnapBtn);
    m_snapSuggestRow->setVisible(false);

    // Channel list - plain QScrollArea so row widgets get real Enter/Leave events.
    m_channelContainer = nullptr;
    m_channelScroll = new QScrollArea;
    m_channelScroll->setWidgetResizable(true);
    m_channelScroll->setFrameShape(QFrame::NoFrame);
    m_channelScroll->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);

    // Output folder - full-width editable path
    auto *outputSep = new QFrame;
    outputSep->setFixedHeight(16);

    auto *saveToLabel = new QLabel("Save to");
    saveToLabel->setForegroundRole(QPalette::PlaceholderText);

    m_outputPathLabel = new QLabel;
    m_outputPathLabel->setTextInteractionFlags(Qt::TextSelectableByMouse);
    m_outputPathLabel->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);

    m_browseBtn = new QPushButton("Change\xe2\x80\xa6");
    connect(m_browseBtn, &QPushButton::clicked, this, &DesgranaWindow::browseOutput);

    auto *outputRow = new QHBoxLayout;
    outputRow->setContentsMargins(0, 0, 0, 0);
    outputRow->setSpacing(8);
    outputRow->addWidget(saveToLabel);
    outputRow->addWidget(m_outputPathLabel, 1);
    outputRow->addWidget(m_browseBtn);

    m_outputWarningLabel = new QLabel("This folder is not empty - files may be overwritten.");
    m_outputWarningLabel->setStyleSheet(QString("QLabel { color: %1; }").arg(kWarningColor));
    m_outputWarningLabel->setWordWrap(true);
    m_outputWarningLabel->setVisible(false);

    m_lowDiskWarningLabel = new QLabel;
    m_lowDiskWarningLabel->setStyleSheet("QLabel { color: #FF3B30; }");
    m_lowDiskWarningLabel->setWordWrap(true);
    m_lowDiskWarningLabel->setVisible(false);

    // Bottom row: extract (right), mirroring macOS layout
    m_splitBtn = new QPushButton("Extract");
    m_splitBtn->setDefault(true);
    // Colors applied dynamically in applyDynamicStyles() to use QPalette::Highlight.
    m_splitBtn->setStyleSheet(
        "QPushButton { border-radius: 4px; padding: 6px 20px; font-weight: bold; }");
    connect(m_splitBtn, &QPushButton::clicked, this, &DesgranaWindow::startSplit);

    auto *btnRow = new QHBoxLayout;
    btnRow->setContentsMargins(0, 0, 0, 0);
    btnRow->addStretch();
    btnRow->addWidget(m_splitBtn);

    auto *layout = new QVBoxLayout(m_readyPage);
    layout->setContentsMargins(20, 12, 20, 16);
    layout->setSpacing(6);
    layout->addLayout(topRow);
    layout->addWidget(m_snapHintLabel);
    layout->addWidget(m_snapSuggestRow);
    layout->addSpacing(4);
    layout->addWidget(m_channelScroll);
    layout->addWidget(outputSep);
    layout->addLayout(outputRow);
    layout->addWidget(m_outputWarningLabel);
    layout->addWidget(m_lowDiskWarningLabel);
    layout->addSpacing(12);
    layout->addLayout(btnRow);
}

void DesgranaWindow::buildSplittingPage() {
    m_splittingPage = new QWidget;

    m_splittingLabel = new QLabel("Extracting\xe2\x80\xa6");
    m_splittingLabel->setAlignment(Qt::AlignCenter);
    {
        QFont f = m_splittingLabel->font();
        f.setPixelSize(20);
        m_splittingLabel->setFont(f);
    }

    m_progress = new QProgressBar;
    m_progress->setRange(0, 0);
    m_progress->setTextVisible(false);

    // The worker deletes the files it wrote when cancelled.
    m_cancelBtn = new QPushButton("Cancel");
    connect(m_cancelBtn, &QPushButton::clicked, this, [this]() {
        if (!m_worker) return;
        m_worker->cancel();
        m_cancelBtn->setEnabled(false);
        m_splittingLabel->setText("Cancelling\xe2\x80\xa6");
    });

    auto *layout = new QVBoxLayout(m_splittingPage);
    layout->setContentsMargins(32, 24, 32, 24);
    layout->setSpacing(0);
    layout->addWidget(m_splittingLabel);
    layout->addSpacing(16);
    layout->addWidget(m_progress);
    layout->addSpacing(16);
    layout->addWidget(m_cancelBtn, 0, Qt::AlignCenter);
}

void DesgranaWindow::buildDonePage() {
    m_donePage = new QWidget;

    auto *checkLabel = new QLabel("\xe2\x9c\x94");
    checkLabel->setAlignment(Qt::AlignCenter);
    checkLabel->setStyleSheet("QLabel { color: #34C759; }");
    {
        QFont f = checkLabel->font();
        f.setPixelSize(40);
        checkLabel->setFont(f);
    }

    auto *titleLabel = new QLabel("Extraction complete");
    titleLabel->setAlignment(Qt::AlignCenter);
    {
        QFont f = titleLabel->font();
        f.setPixelSize(22);
        titleLabel->setFont(f);
    }

    m_summaryLabel = new QLabel;
    m_summaryLabel->setAlignment(Qt::AlignCenter);
    m_summaryLabel->setForegroundRole(QPalette::PlaceholderText);

    m_silentLabel = new QLabel;
    m_silentLabel->setAlignment(Qt::AlignCenter);
    m_silentLabel->setForegroundRole(QPalette::PlaceholderText);

    m_openDirBtn = new QPushButton("Reveal Folder");
    connect(m_openDirBtn, &QPushButton::clicked, this, [this]() {
        // End of the workflow: the file manager takes over.
        if (QDesktopServices::openUrl(QUrl::fromLocalFile(m_lastOutputPath))) QApplication::quit();
    });

    auto *revealRow = new QHBoxLayout;
    revealRow->setAlignment(Qt::AlignCenter);
    revealRow->addWidget(m_openDirBtn);

    // "Open in" row, one button per installed DAW (Ardour/Reaper/Audacity).
    // Detected once at build time; hidden entirely when no DAW is found.
    QHBoxLayout *dawRow = nullptr;
    const std::vector<DawTarget> daws = detectDaws();
    if (!daws.empty()) {
        dawRow = new QHBoxLayout;
        dawRow->setAlignment(Qt::AlignCenter);
        dawRow->setSpacing(8);
        auto *openInLabel = new QLabel("Open in");
        openInLabel->setForegroundRole(QPalette::PlaceholderText);
        dawRow->addWidget(openInLabel);
        for (const DawTarget &d : daws) {
            auto *b = new QPushButton(d.name);
            const int kind = d.kind;
            const QString exe = d.exe;
            connect(b, &QPushButton::clicked, this, [this, kind, exe]() {
                launchDaw(kind, exe, m_session, this);
            });
            dawRow->addWidget(b);
        }
    }

    auto *newSessionLink = new QLabel("<a href=\"new\">New session \xe2\x80\xba</a>");
    connect(newSessionLink, &QLabel::linkActivated, this, [this]() { showIdle(); });

    auto *bottomRow = new QHBoxLayout;
    bottomRow->addStretch();
    bottomRow->addWidget(newSessionLink);

    auto *layout = new QVBoxLayout(m_donePage);
    layout->setContentsMargins(32, 24, 32, 20);
    layout->setSpacing(0);
    layout->addWidget(checkLabel);
    layout->addSpacing(8);
    layout->addWidget(titleLabel);
    layout->addSpacing(8);
    layout->addWidget(m_summaryLabel);
    layout->addWidget(m_silentLabel);
    layout->addSpacing(18);
    layout->addLayout(revealRow);
    if (dawRow) {
        layout->addSpacing(14);
        layout->addLayout(dawRow);
    }
    layout->addSpacing(20);
    layout->addLayout(bottomRow);
}

// ---------------------------------------------------------------------------
// State transitions
// ---------------------------------------------------------------------------

void DesgranaWindow::switchToPage(int index) {
    QWidget *pages[] = {m_idlePage, m_readyPage, m_splittingPage, m_donePage};
    // Release channel scroll fixed height before hiding the ready page so that
    // its layout minimum doesn't stay large while hidden.
    if (m_currentPage == 1 && index != 1 && m_channelScroll) {
        m_channelScroll->setMinimumHeight(0);
        m_channelScroll->setMaximumHeight(QWIDGETSIZE_MAX);
    }
    if (m_currentPage >= 0) pages[m_currentPage]->hide();
    pages[index]->show();
    m_currentPage = index;
    setMinimumHeight(0);
    adjustSize();
}

void DesgranaWindow::showIdle(const QString &error) {
    const bool hasError = !error.isEmpty();
    m_idleErrorLabel->setText(error);
    m_idleErrorLabel->setVisible(hasError);
    m_dropZoneFrame->setStyleSheet(hasError
        ? dropZoneErrorStyle()
        : dropZoneIdleStyle(palette()));
    setWindowTitle("Desgrana");
    switchToPage(0);
}

void DesgranaWindow::showReady() {
    setWindowTitle(m_sessionName + " \xe2\x80\x94 Desgrana");
    m_sessionNameEdit->setText(m_sessionName);

    // "43 min 33 s · 1 of 4 files ⚠ 3 missing"
    int32_t found = 0, expected = 0;
    desgrana_session_takes(m_session.get(), &found, &expected);
    QString status = formatDuration(desgrana_session_duration(m_session.get())) + " \xc2\xb7 ";
    if (expected > found) {
        status += QString("%1 of %2 files <span style=\"color: %3\">\xe2\x9a\xa0 %4 missing</span>")
            .arg(found).arg(expected).arg(kWarningColor).arg(expected - found);
    } else {
        status += plural(found, "file");
    }
    m_statusLabel->setText(status);

    populateChannelList();
    const int rows   = static_cast<int>(sessionTracks().size());
    const int rowH   = QFontMetrics(font()).height() + 2 * kTrackRowMarginV + 4;
    m_channelScroll->setFixedHeight(qMin(rows, kVisibleTrackRows) * rowH);

    // Estimate the bytes the extraction will write: roughly the total size of the
    // source WAV takes (splitting reorganizes the same samples into per-channel files).
    m_expectedOutputBytes = 0;
    const QFileInfo sessionInfo(m_sessionPath);
    if (sessionInfo.isFile()) {
        // Single multichannel WAV (other recorders).
        m_expectedOutputBytes = sessionInfo.size();
    } else {
        const QFileInfoList takes = QDir(m_sessionPath)
            .entryInfoList(QStringList{"*.wav", "*.WAV"}, QDir::Files);
        for (const QFileInfo &fi : takes) m_expectedOutputBytes += fi.size();
    }

    updateOutputPath();
    switchToPage(1);
}

void DesgranaWindow::showSplitting() {
    m_progress->setRange(0, 0);
    m_progress->setValue(0);
    m_splittingLabel->setText(QString("Extracting %1\xe2\x80\xa6").arg(m_sessionName));
    m_cancelBtn->setEnabled(true);
    switchToPage(2);
}

void DesgranaWindow::showDone(int keptMono, int keptStereo, int silentSkipped) {
    m_silentSkipped = silentSkipped;

    // "7 tracks (2 stereo, 5 mono) · 43 min 33 s"
    QStringList kinds;
    if (keptStereo > 0) kinds << QString("%1 stereo").arg(keptStereo);
    if (keptMono   > 0) kinds << QString("%1 mono").arg(keptMono);
    const QString detail = kinds.isEmpty() ? QString() : " (" + kinds.join(", ") + ")";
    m_summaryLabel->setText(plural(keptMono + keptStereo, "track") + detail + " \xc2\xb7 "
                            + formatDuration(desgrana_session_duration(m_session.get())));

    m_silentLabel->setVisible(silentSkipped > 0);
    if (silentSkipped > 0)
        m_silentLabel->setText(plural(silentSkipped, "silent track") + " skipped");

    switchToPage(3);
}

// ---------------------------------------------------------------------------
// Drag and drop
// ---------------------------------------------------------------------------

void DesgranaWindow::dragEnterEvent(QDragEnterEvent *e) {
    if (!e->mimeData()->hasUrls()) return;
    e->acceptProposedAction();
    if (m_currentPage == 0)
        m_dropZoneFrame->setStyleSheet(dropZoneTargetedStyle(palette()));
}

void DesgranaWindow::dragLeaveEvent(QDragLeaveEvent *) {
    if (m_currentPage == 0)
        m_dropZoneFrame->setStyleSheet(m_idleErrorLabel->isVisible()
            ? dropZoneErrorStyle()
            : dropZoneIdleStyle(palette()));
}

void DesgranaWindow::dropEvent(QDropEvent *e) {
    const auto urls = e->mimeData()->urls();
    if (urls.isEmpty()) return;
    const QString path = urls.first().toLocalFile();
    const QString ext  = QFileInfo(path).suffix().toLower();
    if ((ext == "snap" || ext == "scn") && m_currentPage == 1) {
        loadSnap(path);
    } else if (QDir(path).exists() || ext == "wav") {
        // A folder (Behringer session) or a single multichannel WAV (other recorders).
        loadSession(path);
    }
}

// ---------------------------------------------------------------------------
// Session loading
// ---------------------------------------------------------------------------

void DesgranaWindow::loadSession(const QString &path) {
    // The split worker reads the session: never replace it mid-split.
    if (m_splittingPage->isVisible()) return;

    char err[512] = {};
    desgrana_session *session = desgrana_session_open(path.toUtf8().constData(), err, sizeof(err));
    if (!session) {
        showIdle(QString::fromUtf8(err));
        return;
    }

    m_session.reset(session, desgrana_session_close);
    m_sessionPath = path;

    char suggestedSnap[kPathMax] = {};
    desgrana_session_suggested_snap(session, suggestedSnap, sizeof(suggestedSnap));
    m_suggestedSnap = QString::fromUtf8(suggestedSnap);

    char name[256] = {};
    desgrana_session_name(session, name, sizeof(name));
    m_sessionName = QString::fromUtf8(name);
    m_folderNameEdited = false;
    showReady();
    showSnapHint();
}

void DesgranaWindow::showSnapHint() {
    const bool snapFound = m_session && desgrana_session_has_snap(m_session.get());
    const bool suggest = !snapFound && !m_suggestedSnap.isEmpty();

    if (suggest) {
        m_snapSuggestLabel->setText(
            "Snapshot found nearby: " + QFileInfo(m_suggestedSnap).fileName());
    }

    m_snapSuggestRow->setVisible(suggest);
    m_snapHintLabel->setVisible(!snapFound && !suggest);
}

void DesgranaWindow::loadSnap(const QString &snapPath) {
    if (!m_session || m_splittingPage->isVisible()) return;

    char before[256] = {};
    desgrana_session_name(m_session.get(), before, sizeof(before));
    if (desgrana_session_load_snap(m_session.get(), snapPath.toUtf8().constData()) != 0) return;

    // The name changes only when the snapshot has a scene name; keep the user's edit otherwise.
    char after[256] = {};
    desgrana_session_name(m_session.get(), after, sizeof(after));
    if (strcmp(before, after) != 0) {
        m_sessionName = QString::fromUtf8(after);
        m_sessionNameEdit->setText(m_sessionName);
        setWindowTitle(m_sessionName + " \xe2\x80\x94 Desgrana");
        updateOutputPath();
    }

    showSnapHint();
    populateChannelList();
}

void DesgranaWindow::onSessionNameChanged(const QString &name) {
    m_sessionName = name;
    setWindowTitle(name.isEmpty() ? "Desgrana" : name + " \xe2\x80\x94 Desgrana");
    updateOutputPath();
}

void DesgranaWindow::updateOutputPath() {
    QString parent = Prefs::customOutputDir();
    if (parent.isEmpty() || !QDir(parent).exists()) {
        parent = QStandardPaths::writableLocation(QStandardPaths::DesktopLocation);
    }

    m_outputParent = parent;
    if (!m_folderNameEdited) {
        m_folderName = sessionFolderName(m_sessionName);
    }
    checkOutputExists();
}

// <parent>/<folder name>; an empty folder name falls back to the session name.
QString DesgranaWindow::outputPath() const {
    QString folder = sessionFolderName(m_folderName);
    if (folder.isEmpty()) {
        folder = sessionFolderName(m_sessionName);
    }
    return QDir(m_outputParent).filePath(folder);
}

void DesgranaWindow::openPreferences() {
    auto *dlg = new PreferencesDialog(this);
    dlg->setAttribute(Qt::WA_DeleteOnClose);
    connect(dlg, &PreferencesDialog::changed, this, &DesgranaWindow::updateOutputPath);
    dlg->open();
}

void DesgranaWindow::checkOutputExists() {
    const QString target = outputPath();
    m_outputPathLabel->setText(QDir::toNativeSeparators(target));
    m_outputPathLabel->setToolTip(QDir::toNativeSeparators(target));
    m_outputWarningLabel->setVisible(isOccupied(target));

    // Warn if the destination volume has less than 2x the expected output size.
    // Resolve the storage of the nearest existing ancestor (the target dir may not
    // exist yet).
    bool lowDisk = false;
    if (m_expectedOutputBytes > 0) {
        QString probe = target;
        while (!probe.isEmpty() && !QDir(probe).exists()) {
            const QString parent = QFileInfo(probe).absolutePath();
            if (parent == probe) break;   // reached the root
            probe = parent;
        }
        const QStorageInfo storage(probe);
        if (storage.isValid()) {
            const qint64 avail  = storage.bytesAvailable();
            const qint64 needed = m_expectedOutputBytes * 2;
            if (avail < needed) {
                lowDisk = true;
                m_lowDiskWarningLabel->setText(
                    QString("Low disk space: %1 free, about %2 recommended.")
                        .arg(QLocale().formattedDataSize(avail),
                             QLocale().formattedDataSize(needed)));
            }
        }
    }
    m_lowDiskWarningLabel->setVisible(lowDisk);

    adjustSize();
}

void DesgranaWindow::browseOutput() {
    QFileDialog dlg(this, "Save the session folder", outputPath());
    dlg.setAcceptMode(QFileDialog::AcceptSave);
    dlg.setFileMode(QFileDialog::AnyFile);
    dlg.setLabelText(QFileDialog::FileName, "Folder name:");
    // The extraction writes into an existing folder, it never replaces it.
    dlg.setOption(QFileDialog::DontConfirmOverwrite);
    if (dlg.exec() != QDialog::Accepted) return;

    const QStringList selected = dlg.selectedFiles();
    if (selected.isEmpty()) return;

    const QFileInfo chosen(selected.first());
    m_outputParent = chosen.absolutePath();
    m_folderName = chosen.fileName();
    m_folderNameEdited = true;
    checkOutputExists();
}

void DesgranaWindow::browseSession() {
    const QString dir = QFileDialog::getExistingDirectory(
        this, "Choose a session folder",
        QStandardPaths::writableLocation(QStandardPaths::HomeLocation));
    if (!dir.isEmpty()) loadSession(dir);
}

// ---------------------------------------------------------------------------
// Extraction
// ---------------------------------------------------------------------------

void DesgranaWindow::startSplit() {
    if (!m_session) return;
    if (m_outputParent.isEmpty()) {
        browseOutput();
        return;
    }

    m_lastOutputPath = outputPath();
    showSplitting();

    SplitWorker::Params p;
    p.session     = m_session;
    p.outputPath  = m_lastOutputPath;
    if (!Prefs::shortNames()) {
        const QString name = m_sessionName.isEmpty()
            ? QDir(p.outputPath).dirName() : m_sessionName;
        p.prefix = name.trimmed().replace(' ', '_') + "_";
    }
    p.report = Prefs::writeReport() ? DESGRANA_REPORT_JSON : DESGRANA_REPORT_NONE;

    auto *thread = new QThread;
    auto *worker = new SplitWorker(std::move(p));
    worker->moveToThread(thread);

    connect(thread, &QThread::started,   worker, &SplitWorker::run);
    connect(worker, &SplitWorker::progress, this, &DesgranaWindow::onProgress);
    connect(worker, &SplitWorker::done,  this, &DesgranaWindow::onSplitDone);
    connect(worker, &SplitWorker::error, this, &DesgranaWindow::onSplitError);
    connect(worker, &SplitWorker::cancelled, this, &DesgranaWindow::onSplitCancelled);
    connect(worker, &SplitWorker::done,  thread, &QThread::quit);
    connect(worker, &SplitWorker::error, thread, &QThread::quit);
    connect(worker, &SplitWorker::cancelled, thread, &QThread::quit);
    connect(thread, &QThread::finished,  worker, &QObject::deleteLater);
    connect(thread, &QThread::finished,  thread, &QObject::deleteLater);

    m_worker = worker;
    m_splitThread = thread;
    thread->start();
}

void DesgranaWindow::onProgress(int take, int total, double fraction) {
    if (fraction > 0) {
        m_progress->setRange(0, 10000);
        m_progress->setValue(static_cast<int>(fraction * 10000));
    }
    if (total > 1)
        m_splittingLabel->setText(QString("Take %1 / %2").arg(take).arg(total));
}

void DesgranaWindow::onSplitDone(int silentSkipped, int keptMono, int keptStereo) {
    showDone(keptMono, keptStereo, silentSkipped);
}

void DesgranaWindow::onSplitError(const QString &msg) {
    showIdle(msg);
}

void DesgranaWindow::onSplitCancelled() {
    showReady();
}

// Closing mid-split cancels it and waits, so its files are removed.
void DesgranaWindow::closeEvent(QCloseEvent *e) {
    if (m_worker && m_splitThread && m_splitThread->isRunning()) {
        m_worker->cancel();
        m_splitThread->wait();
    }
    QWidget::closeEvent(e);
}

// ---------------------------------------------------------------------------
// Channel list
// ---------------------------------------------------------------------------

void DesgranaWindow::populateChannelList() {
    // Replace the scroll area's widget - QScrollArea deletes the old one.
    m_rowWidgets.clear();
    m_badgeLabels.clear();
    m_chnumLabels.clear();
    auto *container = new QWidget;
    m_channelScroll->setWidget(container);
    m_channelContainer = container;

    auto *vbox = new QVBoxLayout(container);
    vbox->setContentsMargins(0, 0, 0, 0);
    vbox->setSpacing(0);

    for (const Track &track : sessionTracks()) {
        const int ch = track.left;

        auto *row  = new QWidget;
        auto *hbox = new QHBoxLayout(row);
        hbox->setContentsMargins(4, kTrackRowMarginV, 4, kTrackRowMarginV);
        hbox->setSpacing(8);

        const bool stereo = track.right != 0;
        const int r = track.right;

        // One dot per channel, two for a pair, right-aligned against the name.
        auto *dots = new QLabel;
        const int32_t rgb = desgrana_session_channel_color(m_session.get(), ch);
        const QColor color = rgb < 0 ? QColor(kNoColorDot) : QColor::fromRgb(static_cast<QRgb>(rgb));
        dots->setPixmap(channelDots(color, stereo ? kStereoDots : kMonoDots, devicePixelRatioF()));

        dots->setAlignment(Qt::AlignRight | Qt::AlignVCenter);
        dots->setFixedWidth(kStereoDots * kDotDiameter + kStereoDotGap);
        dots->setToolTip(stereo ? "stereo" : "mono");

        auto *name  = new QLabel;
        auto *chNum = new QLabel;
        chNum->setAlignment(Qt::AlignRight | Qt::AlignVCenter);
        m_chnumLabels[ch] = chNum;

        QLabel *badge = nullptr;
        if (stereo) {
            badge = new QLabel("stereo");
            m_badgeLabels[ch] = badge;

            name->setText(track.label.isEmpty() ? QString("ch %1\xe2\x80\x93%2").arg(ch).arg(r) : track.label);
            chNum->setText(QString("ch %1\xe2\x80\x93%2").arg(ch).arg(r));

            row->setProperty("ch",       ch);
            row->setProperty("partner",  0);
            row->setCursor(Qt::PointingHandCursor);
            name->setToolTip("Click to split to mono");
            m_rowWidgets[ch] = row;
        } else {
            name->setText(track.label.isEmpty() ? QString("ch %1").arg(ch) : track.label);
            chNum->setText(QString("ch %1").arg(ch));

            const int partner = desgrana_session_link_partner(m_session.get(), ch);
            const bool linkable = partner != 0;
            row->setProperty("ch",       ch);
            row->setProperty("partner",  partner);
            if (linkable) {
                row->setCursor(Qt::PointingHandCursor);
                name->setToolTip("Click to pair with adjacent channel");
            }
            m_rowWidgets[ch] = row;
        }

        row->setAttribute(Qt::WA_Hover);
        row->installEventFilter(this);

        hbox->addWidget(dots);
        hbox->addWidget(name, 1);
        if (badge) {
            hbox->addWidget(badge);
        }
        hbox->addWidget(chNum);

        vbox->addWidget(row);
    }

    vbox->addStretch();
    applyDynamicStyles();
}

bool DesgranaWindow::eventFilter(QObject *obj, QEvent *event) {
    auto *w = qobject_cast<QWidget *>(obj);
    if (w && w->parent() == m_channelContainer) {
        if (event->type() == QEvent::HoverEnter) {
            QColor hoverColor = palette().color(QPalette::Highlight);
            hoverColor.setAlphaF(0.06);
            auto applyHover = [hoverColor](QWidget *w) {
                w->setAutoFillBackground(true);
                auto pal = w->palette();
                pal.setColor(QPalette::Window, hoverColor);
                w->setPalette(pal);
            };
            applyHover(w);
            const int partner = w->property("partner").toInt();
            if (partner > 0 && m_rowWidgets.count(partner))
                applyHover(m_rowWidgets[partner]);
            return false;
        }
        if (event->type() == QEvent::HoverLeave) {
            w->setAutoFillBackground(false);
            const int partner = w->property("partner").toInt();
            if (partner > 0 && m_rowWidgets.count(partner))
                m_rowWidgets[partner]->setAutoFillBackground(false);
            return false;
        }
        if (event->type() == QEvent::MouseButtonPress) {
            handleChannelRowClick(w);
            return true;
        }
    }
    if (obj == m_dropZoneFrame && event->type() == QEvent::MouseButtonRelease) {
        browseSession();
        return true;
    }
    return QWidget::eventFilter(obj, event);
}

std::vector<DesgranaWindow::Track> DesgranaWindow::sessionTracks() const {
    std::vector<Track> tracks;
    if (!m_session) return tracks;

    const int32_t count = desgrana_session_track_count(m_session.get());
    for (int32_t i = 0; i < count; i++) {
        int32_t left = 0, right = 0;
        char label[256] = {};
        desgrana_session_track(m_session.get(), i, &left, &right, label, sizeof(label));
        tracks.push_back({left, right, QString::fromUtf8(label)});
    }
    return tracks;
}

void DesgranaWindow::handleChannelRowClick(QWidget *row) {
    desgrana_session_toggle_link(m_session.get(), row->property("ch").toInt());

    populateChannelList();

    const int rows   = static_cast<int>(sessionTracks().size());
    const int rowH   = QFontMetrics(font()).height() + 2 * kTrackRowMarginV + 4;
    m_channelScroll->setFixedHeight(qMin(rows, kVisibleTrackRows) * rowH);
    adjustSize();
}

// ---------------------------------------------------------------------------
// Update check
// ---------------------------------------------------------------------------

void DesgranaWindow::checkForUpdate() {
    const int32_t due = desgrana_update_due(
        Prefs::updateEnabledSetting(),
        Prefs::updateIntervalSetting(),
        Prefs::lastUpdateCheck());

    if (!due) {
        return;
    }

    // Mark the check as performed before spawning the thread, so a second
    // launch during a slow request won't trigger a duplicate check.
    Prefs::setLastUpdateCheck(QDateTime::currentSecsSinceEpoch());

    // desgrana_check_update blocks until the HTTP response arrives - run it
    // on a background thread and marshal the result back to the main thread.
    QThread *thread = QThread::create([this]() {
        desgrana_check_update(
            DESGRANA_VERSION,
            [](const char *latest, const char * /*notes*/, const char *url, void *ud) {
                if (!latest) return;
                auto *win      = static_cast<DesgranaWindow *>(ud);
                QString latestStr = QString::fromUtf8(latest);
                QString urlStr    = url ? QString::fromUtf8(url) : QString();
                QMetaObject::invokeMethod(win, [win, latestStr, urlStr]() {
                    const QString link = urlStr.isEmpty()
                        ? latestStr
                        : QString("<a href=\"%1\">%2</a>").arg(urlStr, latestStr);
                    win->m_updateLabel->setText(QString("Update available: %1").arg(link));
                    win->m_updateLabel->setVisible(true);
                }, Qt::QueuedConnection);
            },
            this
        );
    });
    connect(thread, &QThread::finished, thread, &QObject::deleteLater);
    thread->start();
}

// ---------------------------------------------------------------------------
// Dynamic styling (palette-aware)
// ---------------------------------------------------------------------------

void DesgranaWindow::applyDynamicStyles() {
    const QPalette pal = palette();

    // Drop zone -- re-apply the current state's stylesheet with updated colors.
    if (m_currentPage == 0)
        m_dropZoneFrame->setStyleSheet(m_idleErrorLabel->isVisible()
            ? dropZoneErrorStyle()
            : dropZoneIdleStyle(pal));

    // Extract button and Reveal Folder button -- QPalette::Highlight as background.
    {
        const QColor bg     = pal.color(QPalette::Highlight);
        const QColor fg     = pal.color(QPalette::HighlightedText);
        const QColor bgHov  = bg.darker(115);
        const QString style =
            QString("QPushButton { background: %1; color: %2; border-radius: 4px;"
                    "              padding: 6px 20px; font-weight: bold; }"
                    "QPushButton:hover { background: %3; }")
                .arg(bg.name(), fg.name(), bgHov.name());
        m_splitBtn->setStyleSheet(style);
        m_openDirBtn->setStyleSheet(style);
    }

    // Session name field -- no default border; QPalette::PlaceholderText at 22%
    // opacity on hover.
    {
        QColor hoverBorder = pal.color(QPalette::PlaceholderText);
        hoverBorder.setAlphaF(0.22);
        m_sessionNameEdit->setStyleSheet(
            QString("QLineEdit { border: none; background: transparent; padding: 2px 0; }"
                    "QLineEdit:hover { border: 1px solid %1; border-radius: 5px; }")
                .arg(paletteRgba(hoverBorder)));
    }

    // Channel list "stereo" labels and channel number labels.
    if (!m_badgeLabels.empty()) {
        const QColor wt = pal.color(QPalette::Text);
        const QColor bg = pal.color(QPalette::Base);
        auto blended = [&](double a) -> QString {
            return QColor(
                qRound(wt.red()   * a + bg.red()   * (1 - a)),
                qRound(wt.green() * a + bg.green() * (1 - a)),
                qRound(wt.blue()  * a + bg.blue()  * (1 - a))
            ).name();
        };
        const QString bs = QString("QLabel { color: %1; }").arg(blended(0.65));
        const QString cs = QString("QLabel { color: %1; }").arg(blended(0.55));
        for (auto &[ch, lbl] : m_badgeLabels) lbl->setStyleSheet(bs);
        for (auto &[ch, lbl] : m_chnumLabels) lbl->setStyleSheet(cs);
    }

    // Update label -- let the <a href> element inherit QPalette::Link; no color override needed.
}

void DesgranaWindow::changeEvent(QEvent *e) {
    if (e->type() == QEvent::PaletteChange)
        applyDynamicStyles();
    QWidget::changeEvent(e);
}
