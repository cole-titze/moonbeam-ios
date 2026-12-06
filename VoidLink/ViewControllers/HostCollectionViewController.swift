//
//  HostCollectionViewController.swift
//  VoidLink
//
//  Created by True砖家 on 2025/5/28.
//  Copyright 2025 True砖家 @ Bilibili. All rights reserved.
//

import UIKit

@objcMembers
class HostCell: UICollectionViewCell {
    var cardView: HostCardView?
    private weak var parentVC: UIViewController?

    override func prepareForReuse() {
        super.prepareForReuse()
        cardView?.removeFromSuperview()
        cardView = nil
    }

    private func getHostCardSizeFactor() -> CGFloat {
        let dummyHost = TemporaryHost()
        let dummyCard = HostCardView(host: dummyHost)
        return contentView.bounds.size.height / dummyCard.size.height
    }

    private func viewController() -> UIViewController? {
        var responder: UIResponder? = self
        while let current = responder {
            if let viewController = current as? UIViewController {
                return viewController
            }
            responder = current.next
        }
        return nil
    }

    private func assignDelegateForHostCard() {
        parentVC = viewController()?.parent
        if let parentVC, parentVC.conforms(to: HostCardActionDelegate.self) {
            cardView?.delegate = parentVC as? HostCardActionDelegate
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        assignDelegateForHostCard()
    }

    @objc(configureWithHost:)
    func configure(with host: TemporaryHost) {
        if cardView == nil {
            cardView = HostCardView(host: host, andSizeFactor: getHostCardSizeFactor())
            assignDelegateForHostCard()
            if let cardView, cardView.superview == nil {
                contentView.addSubview(cardView)
                NSLayoutConstraint.activate([
                    cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                    cardView.topAnchor.constraint(equalTo: contentView.topAnchor),
                ])
            }
        }
    }
}

@objcMembers
class HostCollectionViewController: UICollectionViewController, UICollectionViewDelegateFlowLayout {
    var interItemMinimumSpacing: CGFloat = 10
    var minimumLineSpacing: CGFloat = 10
    var cellSize: CGSize = .zero
    private(set) var items = NSMutableArray()
    /// Every host, whatever the mode; `items` holds the ones the mode shows.
    private(set) var allHosts = NSMutableArray()
    /// The mode switcher's filter: a HostProtocol raw value, or -1 to show
    /// every host (tvOS, which has no switcher).
    var protocolFilter: Int = -1 {
        didSet { if oldValue != protocolFilter { applyProtocolFilter() } }
    }
    /// Shown when the mode has no hosts.
    var emptyMessage: String? {
        didSet { emptyLabel.text = emptyMessage; updateEmptyState() }
    }
    private let emptyLabel = UILabel()
    /// Room for a bar floating over the bottom (the mode tab bar), used once
    /// the hosts fill the screen and scroll.
    var overlayBottomInset: CGFloat = 0
    private let emptyStateHeight: CGFloat = 160
    weak var deeplinkCoordinator: DeeplinkCoordinator?

    private var collectionViewHeightConstraint: NSLayoutConstraint?
    private var superViewBottomConstraint: NSLayoutConstraint?
    private let flowLayout: UICollectionViewFlowLayout
    private var horizontalPadding: CGFloat

    @objc init() {
        let layout = UICollectionViewFlowLayout()
        flowLayout = layout

        switch UIDevice.current.userInterfaceIdiom {
        case .phone:
            horizontalPadding = PublicUtils.isFoldableIPhone ? 22 : 5
        case .pad:
            fallthrough
        default:
            horizontalPadding = 75
        }

        layout.sectionInset = UIEdgeInsets(top: 7, left: horizontalPadding, bottom: 0, right: horizontalPadding)
        super.init(collectionViewLayout: layout)

        collectionViewHeightConstraint = collectionView.heightAnchor.constraint(equalToConstant: 50)
        collectionViewHeightConstraint?.isActive = true
    }

    required init?(coder: NSCoder) {
        flowLayout = UICollectionViewFlowLayout()
        switch UIDevice.current.userInterfaceIdiom {
        case .phone:
            horizontalPadding = 5
        case .pad:
            fallthrough
        default:
            horizontalPadding = 75
        }
        super.init(coder: coder)
    }

    func updateTheme() {
        collectionView.backgroundColor = ThemeManager.hostViewBackgroundColor
        for case let cell as HostCell in collectionView.visibleCells {
            cell.cardView?.updateTheme()
        }
    }

    @objc(refreshHostCardForHost:)
    func refreshHostCard(for host: TemporaryHost) {
        guard isViewLoaded else { return }
        for case let cell as HostCell in collectionView.visibleCells {
            cell.cardView?.refreshHostContents(for: host)
        }
        deeplinkCoordinator?.reportOnlineHost(host)
        refreshHostNavigationHudIfActive(for: host)
    }

    @available(iOS 13.0, *)
    func refreshHostNavigationHudIfActive(for host: TemporaryHost? = nil) {
        guard ControllerNavigator.uiNavigationDelegate === self,
              ControllerNavigator.radialMenuView == nil else { return }
        if let host {
            guard let index = controllerNavigationSelectedIndexPath?.item,
                  index >= 0, index < items.count, (items[index] as? TemporaryHost) === host else { return }
        }
        GamepadNavigationIllustrationHud.updateHud()
    }

    func reportOnlineHostsForDeeplink() {
        for case let host as TemporaryHost in items {
            deeplinkCoordinator?.reportOnlineHost(host)
        }
    }

    func refreshVisibleHostCards() {
        guard isViewLoaded else { return }
        for case let cell as HostCell in collectionView.visibleCells {
            cell.cardView?.refreshHostContents()
        }
        refreshHostNavigationHudIfActive()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.register(HostCell.self, forCellWithReuseIdentifier: "HostCell")
        collectionView.alwaysBounceVertical = false
        collectionView.showsVerticalScrollIndicator = false
        emptyLabel.numberOfLines = 0
        emptyLabel.textAlignment = .center
        emptyLabel.font = .preferredFont(forTextStyle: .body)
        emptyLabel.textColor = .secondaryLabel
        emptyLabel.text = emptyMessage
        emptyLabel.isHidden = true
        collectionView.backgroundView = emptyLabel
        updateEmptyState()
        updateTheme()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
    }

    func addHost(_ host: TemporaryHost) {
        if !allHosts.contains(host) {
            allHosts.add(host)
        }
        if shows(host) && !items.contains(host) {
            items.add(host)
            collectionView.reloadData()
            updateEmptyState()
        }
        deeplinkCoordinator?.reportOnlineHost(host)
    }

    func removeHost(_ host: TemporaryHost) {
        allHosts.remove(host)
        if items.contains(host) {
            items.remove(host)
            collectionView.reloadData()
            updateEmptyState()
            refreshHostNavigationHudIfActive()
        }
    }

    func removeLastItem() {
        if let last = items.lastObject {
            allHosts.remove(last)
            items.removeLastObject()
            collectionView.reloadData()
            updateEmptyState()
            refreshHostNavigationHudIfActive()
        }
    }

    private func shows(_ host: TemporaryHost) -> Bool {
        protocolFilter < 0 || Int(host.hostProtocol.rawValue) == protocolFilter
    }

    private func applyProtocolFilter() {
        items = NSMutableArray(array: allHosts.filter { ($0 as? TemporaryHost).map(shows) ?? false })
        controllerNavigationSelectedIndexPath = nil
        guard isViewLoaded else { return }
        collectionView.reloadData()
        updateEmptyState()
        view.setNeedsLayout()
    }

    private func updateEmptyState() {
        emptyLabel.isHidden = !(items.count == 0 && emptyMessage != nil)
        if isViewLoaded { view.setNeedsLayout() }
    }

    /// The grid sizes itself to its content, so an empty mode keeps some
    /// height for its message.
    private func fittedHeight(_ contentHeight: CGFloat) -> CGFloat {
        emptyLabel.isHidden ? contentHeight : max(contentHeight, emptyStateHeight)
    }

    private func numberOfRowsInCollectionView() -> Int {
        let itemCount = collectionView.numberOfItems(inSection: 0)
        if itemCount == 0 {
            return 0
        }

        var rowYs = Set<NSNumber>()
        for index in 0..<itemCount {
            let indexPath = IndexPath(item: index, section: 0)
            if let attr = flowLayout.layoutAttributesForItem(at: indexPath) {
                let y = attr.frame.minY
                rowYs.insert(NSNumber(value: Double(round(y))))
            }
        }

        return rowYs.count
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()

        let contentHeight = collectionView.collectionViewLayout.collectionViewContentSize.height
        if let superview = view.superview {
            let contentExceedsView = contentHeight > superview.bounds.size.height - view.frame.origin.y
            let bottomInset = contentExceedsView ? overlayBottomInset : 0
            if collectionView.contentInset.bottom != bottomInset {
                collectionView.contentInset.bottom = bottomInset
            }
            if contentExceedsView {
                if superViewBottomConstraint == nil {
                    superViewBottomConstraint = view.bottomAnchor.constraint(equalTo: superview.safeAreaLayoutGuide.bottomAnchor)
                    superViewBottomConstraint?.isActive = true
                }
            } else {
                collectionViewHeightConstraint?.constant = fittedHeight(contentHeight)
            }
        } else {
            collectionViewHeightConstraint?.constant = fittedHeight(contentHeight)
        }
        
        if PublicUtils.isTVOS {
            flowLayout.sectionInset = UIEdgeInsets(top: PublicUtils.tvOS26Aavailable ? 43 : 30, left: horizontalPadding, bottom: 0, right: horizontalPadding)
            return
        }
        
        if PublicUtils.isFoldableIPhone {
            flowLayout.sectionInset = UIEdgeInsets(top: 20, left: horizontalPadding, bottom: 0, right: horizontalPadding)
            return
        }

        switch numberOfRowsInCollectionView() {
        case 1:
            flowLayout.sectionInset = UIEdgeInsets(
                top: (PublicUtils.liquidGlassEnabled && PublicUtils.isIPhone) ? 35 : 50,
            left: horizontalPadding, bottom: 0, right: horizontalPadding)
        case 2:
            flowLayout.sectionInset = UIEdgeInsets(top: 17, left: horizontalPadding, bottom: 0, right: horizontalPadding)
        default:
            flowLayout.sectionInset = UIEdgeInsets(top: 10, left: horizontalPadding, bottom: 0, right: horizontalPadding)
        }
    }

    override func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        items.count
    }

    override func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "HostCell", for: indexPath) as! HostCell
        if let host = items[indexPath.item] as? TemporaryHost {
            cell.configure(with: host)
        }
        if #available(iOS 13.0, *) {
            applyControllerNavigationHighlight(to: cell, highlighted: indexPath == controllerNavigationSelectedIndexPath)
        }
        return cell
    }

    override func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        (cell as? HostCell)?.cardView?.refreshHostContents()
        if indexPath == controllerNavigationSelectedIndexPath {
            refreshHostNavigationHudIfActive()
        }
    }

    func collectionView(_ collectionView: UICollectionView,
                        layout collectionViewLayout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        cellSize
    }

    func collectionView(_ collectionView: UICollectionView,
                        layout collectionViewLayout: UICollectionViewLayout,
                        minimumInteritemSpacingForSectionAt section: Int) -> CGFloat {
        interItemMinimumSpacing
    }

    func collectionView(_ collectionView: UICollectionView,
                        layout collectionViewLayout: UICollectionViewLayout,
                        minimumLineSpacingForSectionAt section: Int) -> CGFloat {
        minimumLineSpacing
    }
}
