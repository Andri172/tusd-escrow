// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title TusdEscrow
/// @notice Escrow bounties paid in tUSD8 on the QDay Aevum testnet.
/// @dev A poster locks tUSD8 in this contract for a task. A worker claims the
///      bounty, submits proof of work, and the poster releases the escrow on
///      approval — or rejects it, in which case the worker may improve and
///      resubmit. If the work deadline passes with no submission, the poster
///      reclaims the escrow. If the poster stays silent for REVIEW_WINDOW
///      after a submission, the worker can release the escrow themselves, so
///      funds can never be trapped by an unresponsive poster.
///
///      The contract also keeps a small payee registry (name -> address),
///      a Confirmation-of-Payee building block: QDay's ERC-8004 registry is
///      not open to builders in this challenge (per the starter-kit docs),
///      so the name mapping lives here until it can graduate on-chain.
///
///      Permissions disclosure: this contract has NO owner and NO admin
///      functions. Nobody — including the deployer — can move escrowed funds
///      except through the bounty lifecycle below, pause the contract, or
///      change any parameter. Escrowed tUSD8 leaves the contract only to
///      (a) the worker of that bounty on release, or (b) the poster of that
///      bounty on cancel / reclaim. There are no fees.

/// @notice Minimal ERC-20 surface used by the escrow (tUSD8 is a standard
///         ERC-20 with 6 decimals).
interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

contract TusdEscrow {
    /// @notice The escrowed token. On QDay Aevum testnet (chain 44005) this is
    ///         tUSD8 at 0x456569838f1d43009A91ebA4263147Afd7233483.
    IERC20 public immutable token;

    /// @notice How long a poster has to react after a submission before the
    ///         worker may release the escrow themselves.
    uint256 public constant REVIEW_WINDOW = 3 days;

    /// @notice Minimum escrow per bounty, in tUSD8 base units (6 decimals):
    ///         100_000 = 0.10 tUSD8. Spam control, not a fee; fully escrowed.
    uint256 public constant MIN_BOUNTY = 100_000;

    enum Status {
        Open, // posted, waiting for a worker
        Claimed, // a worker claimed it and is working
        Submitted, // worker submitted, waiting for the poster
        Released, // escrow paid to the worker (terminal)
        Refunded // escrow returned to the poster (terminal)
    }

    struct Bounty {
        address poster;
        address worker;
        address designatedWorker; // address(0) = open to any worker
        uint256 amount; // escrowed tUSD8 base units (6 decimals)
        uint64 workDeadline; // submit-by time (unix seconds)
        uint64 submittedAt; // when the latest submission happened (0 = none)
        Status status;
        string title;
        string detailURI; // off-chain task description (e.g. ipfs:// or https://)
        string proofURI; // off-chain work proof submitted by the worker
    }

    Bounty[] private _bounties;

    /// @notice Lifetime number of bounties ever posted.
    uint256 public totalPosted;
    /// @notice Lifetime escrow volume released to workers, in tUSD8 base units.
    uint256 public totalReleasedVolume;
    /// @notice Number of distinct addresses that have claimed or submitted work.
    uint256 public uniqueWorkers;

    mapping(address => bool) private _countedWorker;
    /// @notice Bounties completed by a worker (escrow released to them).
    mapping(address => uint256) public completedCount;
    /// @notice Total tUSD8 base units ever earned by a worker through this board.
    mapping(address => uint256) public totalEarned;
    /// @notice Bounties posted by an address.
    mapping(address => uint256) public postedCount;

    // ----- payee registry (name -> address) -----

    /// @notice The payee name registered by an account ("" if none).
    mapping(address => string) public payeeNameOf;
    /// @notice Owner of a payee name, keyed by keccak256(name bytes).
    mapping(bytes32 => address) private _nameOwner;

    event BountyPosted(
        uint256 indexed id, address indexed poster, address designatedWorker, uint256 amount, uint64 workDeadline, string title
    );
    event BountyClaimed(uint256 indexed id, address indexed worker);
    event WorkSubmitted(uint256 indexed id, address indexed worker, string proofURI);
    event WorkRejected(uint256 indexed id, address indexed poster);
    event BountyReleased(uint256 indexed id, address indexed worker, uint256 amount, bool byPoster);
    event BountyRefunded(uint256 indexed id, address indexed poster, uint256 amount, string reason);
    event PayeeRegistered(address indexed account, string name);

    error BountyTooSmall();
    error DeadlineInPast();
    error BadStatus();
    error NotPoster();
    error NotWorker();
    error NotDesignated();
    error PosterCannotClaim();
    error DeadlineNotReached();
    error ReviewWindowOpen();
    error TransferFailed();
    error Reentrant();
    error InvalidName();
    error NameTaken();
    error PayeeNotFound();

    uint256 private _lock = 1;

    modifier nonReentrant() {
        if (_lock != 1) revert Reentrant();
        _lock = 2;
        _;
        _lock = 1;
    }

    /// @param token_ The ERC-20 used for escrow (tUSD8 on Aevum testnet).
    constructor(address token_) {
        token = IERC20(token_);
    }

    // ----- payee registry -----

    /// @notice Register (or change) your payee name. Names are exact-match and
    ///         case-sensitive, 1–32 bytes, and unique across the registry.
    ///         Re-registering frees your previous name.
    function registerPayee(string calldata name) external {
        uint256 len = bytes(name).length;
        if (len == 0 || len > 32) revert InvalidName();
        bytes32 key = keccak256(bytes(name));
        address owner = _nameOwner[key];
        if (owner != address(0) && owner != msg.sender) revert NameTaken();

        string memory old = payeeNameOf[msg.sender];
        if (bytes(old).length != 0) {
            delete _nameOwner[keccak256(bytes(old))];
        }
        _nameOwner[key] = msg.sender;
        payeeNameOf[msg.sender] = name;
        emit PayeeRegistered(msg.sender, name);
    }

    /// @notice Resolve a payee name to its address (address(0) if unregistered).
    function resolvePayee(string calldata name) external view returns (address) {
        return _nameOwner[keccak256(bytes(name))];
    }

    // ----- bounty lifecycle -----

    /// @notice Post a bounty open to any worker, escrowing `amount` tUSD8.
    ///         The caller must have approved this contract for at least
    ///         `amount` tUSD8 first (standard ERC-20 approve).
    /// @param title Short human-readable task title (stored on-chain).
    /// @param detailURI Off-chain description of the task and acceptance criteria.
    /// @param amount Escrow amount in tUSD8 base units (6 decimals).
    /// @param workDeadline Unix time by which the worker must submit.
    /// @return id The new bounty's id.
    function postBounty(string calldata title, string calldata detailURI, uint256 amount, uint64 workDeadline)
        external
        nonReentrant
        returns (uint256 id)
    {
        return _post(title, detailURI, amount, workDeadline, address(0));
    }

    /// @notice Post a bounty addressed to a registered payee name
    ///         (Confirmation of Payee): only the address that name resolves
    ///         to may claim it. The name is resolved at posting time, so a
    ///         later rename never redirects an existing bounty.
    /// @param payeeName A name previously registered via registerPayee.
    function postBountyTo(
        string calldata payeeName,
        string calldata title,
        string calldata detailURI,
        uint256 amount,
        uint64 workDeadline
    ) external nonReentrant returns (uint256 id) {
        address designated = _nameOwner[keccak256(bytes(payeeName))];
        if (designated == address(0)) revert PayeeNotFound();
        if (designated == msg.sender) revert PosterCannotClaim();
        return _post(title, detailURI, amount, workDeadline, designated);
    }

    /// @notice Claim an open bounty and become its worker.
    function claimBounty(uint256 id) external {
        Bounty storage b = _get(id);
        if (b.status != Status.Open) revert BadStatus();
        if (msg.sender == b.poster) revert PosterCannotClaim();
        if (b.designatedWorker != address(0) && msg.sender != b.designatedWorker) revert NotDesignated();
        b.worker = msg.sender;
        b.status = Status.Claimed;
        _countWorker(msg.sender);
        emit BountyClaimed(id, msg.sender);
    }

    /// @notice Submit work for a claimed bounty. Only the claiming worker.
    /// @param proofURI Off-chain proof of the finished work.
    function submitWork(uint256 id, string calldata proofURI) external {
        Bounty storage b = _get(id);
        if (msg.sender != b.worker) revert NotWorker();
        if (b.status != Status.Claimed && b.status != Status.Submitted) revert BadStatus();
        // The worker may refine their proof while Submitted until the poster
        // acts; each submission restarts the review window.
        b.proofURI = proofURI;
        b.submittedAt = uint64(block.timestamp);
        b.status = Status.Submitted;
        _countWorker(msg.sender);
        emit WorkSubmitted(id, msg.sender, proofURI);
    }

    /// @notice Poster rejects a submission; the bounty returns to Claimed so
    ///         the worker can improve and resubmit before the work deadline.
    function rejectWork(uint256 id) external {
        Bounty storage b = _get(id);
        if (msg.sender != b.poster) revert NotPoster();
        if (b.status != Status.Submitted) revert BadStatus();
        b.status = Status.Claimed;
        b.submittedAt = 0;
        emit WorkRejected(id, msg.sender);
    }

    /// @notice Poster approves the submission and releases the escrow to the worker.
    function approveAndRelease(uint256 id) external nonReentrant {
        Bounty storage b = _get(id);
        if (msg.sender != b.poster) revert NotPoster();
        if (b.status != Status.Submitted) revert BadStatus();
        _release(id, b, true);
    }

    /// @notice Worker releases the escrow themselves when the poster has not
    ///         reacted within REVIEW_WINDOW after the submission.
    function releaseAfterReviewWindow(uint256 id) external nonReentrant {
        Bounty storage b = _get(id);
        if (msg.sender != b.worker) revert NotWorker();
        if (b.status != Status.Submitted) revert BadStatus();
        if (block.timestamp < uint256(b.submittedAt) + REVIEW_WINDOW) revert ReviewWindowOpen();
        _release(id, b, false);
    }

    /// @notice Poster cancels a bounty that nobody has claimed yet.
    function cancelBounty(uint256 id) external nonReentrant {
        Bounty storage b = _get(id);
        if (msg.sender != b.poster) revert NotPoster();
        if (b.status != Status.Open) revert BadStatus();
        _refund(id, b, "cancelled");
    }

    /// @notice Poster reclaims the escrow when the work deadline passed
    ///         without any submission (status Claimed, never submitted).
    function reclaimExpired(uint256 id) external nonReentrant {
        Bounty storage b = _get(id);
        if (msg.sender != b.poster) revert NotPoster();
        if (b.status != Status.Claimed) revert BadStatus();
        if (block.timestamp <= b.workDeadline) revert DeadlineNotReached();
        _refund(id, b, "expired");
    }

    /// @notice Poster reclaims the escrow of an unclaimed bounty after its deadline.
    function reclaimUnclaimed(uint256 id) external nonReentrant {
        Bounty storage b = _get(id);
        if (msg.sender != b.poster) revert NotPoster();
        if (b.status != Status.Open) revert BadStatus();
        if (block.timestamp <= b.workDeadline) revert DeadlineNotReached();
        _refund(id, b, "unclaimed");
    }

    // ----- views -----

    function bountyCount() external view returns (uint256) {
        return _bounties.length;
    }

    function getBounty(uint256 id) external view returns (Bounty memory) {
        return _get(id);
    }

    /// @notice Read a page of bounties (oldest first). For the demo page.
    function getBounties(uint256 offset, uint256 limit) external view returns (Bounty[] memory page) {
        uint256 n = _bounties.length;
        if (offset >= n || limit == 0) return new Bounty[](0);
        uint256 end = offset + limit;
        if (end > n) end = n;
        page = new Bounty[](end - offset);
        for (uint256 i = offset; i < end; i++) {
            page[i - offset] = _bounties[i];
        }
    }

    // ----- internals -----

    function _post(
        string calldata title,
        string calldata detailURI,
        uint256 amount,
        uint64 workDeadline,
        address designatedWorker
    ) internal returns (uint256 id) {
        if (amount < MIN_BOUNTY) revert BountyTooSmall();
        if (workDeadline <= block.timestamp) revert DeadlineInPast();

        // Pull the escrow first; state is only written after the funds are in,
        // so a failed transfer can never create an unfunded bounty.
        _pull(msg.sender, amount);

        id = _bounties.length;
        _bounties.push(
            Bounty({
                poster: msg.sender,
                worker: address(0),
                designatedWorker: designatedWorker,
                amount: amount,
                workDeadline: workDeadline,
                submittedAt: 0,
                status: Status.Open,
                title: title,
                detailURI: detailURI,
                proofURI: ""
            })
        );
        totalPosted += 1;
        postedCount[msg.sender] += 1;
        emit BountyPosted(id, msg.sender, designatedWorker, amount, workDeadline, title);
    }

    function _get(uint256 id) internal view returns (Bounty storage) {
        // Out-of-range ids revert here, which is the intended behaviour.
        return _bounties[id];
    }

    function _countWorker(address account) internal {
        if (!_countedWorker[account]) {
            _countedWorker[account] = true;
            uniqueWorkers += 1;
        }
    }

    function _release(uint256 id, Bounty storage b, bool byPoster) internal {
        uint256 amount = b.amount;
        address worker = b.worker;
        // Effects before the external call; the escrow is zeroed up front so
        // the amount can never be paid twice.
        b.status = Status.Released;
        b.amount = 0;
        completedCount[worker] += 1;
        totalEarned[worker] += amount;
        totalReleasedVolume += amount;
        _pay(worker, amount);
        emit BountyReleased(id, worker, amount, byPoster);
    }

    function _refund(uint256 id, Bounty storage b, string memory reason) internal {
        uint256 amount = b.amount;
        address poster = b.poster;
        b.status = Status.Refunded;
        b.amount = 0;
        _pay(poster, amount);
        emit BountyRefunded(id, poster, amount, reason);
    }

    /// @dev Pull `amount` tokens from `from` into escrow. Tolerates ERC-20s
    ///      that return no bool, reverts on any failure.
    function _pull(address from, uint256 amount) internal {
        (bool ok, bytes memory data) =
            address(token).call(abi.encodeCall(IERC20.transferFrom, (from, address(this), amount)));
        if (!ok || (data.length != 0 && !abi.decode(data, (bool)))) revert TransferFailed();
    }

    /// @dev Pay `amount` escrowed tokens out to `to`, with the same checks.
    function _pay(address to, uint256 amount) internal {
        (bool ok, bytes memory data) = address(token).call(abi.encodeCall(IERC20.transfer, (to, amount)));
        if (!ok || (data.length != 0 && !abi.decode(data, (bool)))) revert TransferFailed();
    }
}
