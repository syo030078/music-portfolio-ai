class ProposalAcceptanceService
  Result = Struct.new(:success?, :proposal, :contract, :conversation, :error, :status, keyword_init: true)

  def self.call(proposal:, actor:)
    new(proposal, actor).call
  end

  def initialize(proposal, actor)
    @proposal = proposal
    @actor = actor
  end

  # 確認と書き込みの間に別の承諾が割り込むと契約が二重にできるため、
  # 案件の行をロックし、最新の状態を読み直してから確認・書き込みを行う
  def call
    return failure('権限がありません', :forbidden) unless actor_can_accept?

    ActiveRecord::Base.transaction do
      proposal.job.lock!
      proposal.reload
      state_error || accept!
    end
  rescue ActiveRecord::RecordNotUnique
    failure('契約が既に存在します', :unprocessable_entity)
  rescue ActiveRecord::RecordInvalid => e
    failure(e.record.errors.full_messages.join(', '), :unprocessable_entity)
  end

  private

  attr_reader :proposal, :actor

  def state_error
    return failure('提案は既に承諾されています', :unprocessable_entity) if proposal.accepted?
    return failure('提案は既に拒否されています', :unprocessable_entity) if proposal.rejected?
    return failure('案件は既に契約済みです', :unprocessable_entity) if job_contracted?
    return failure('案件が公開されていません', :unprocessable_entity) unless proposal.job.published?
    return failure('契約が既に存在します', :unprocessable_entity) if proposal.contract.present?

    nil
  end

  def accept!
    proposal.update!(status: 'accepted')
    proposal.job.update!(status: 'contracted')

    contract = Contract.create!(
      proposal: proposal,
      client: proposal.job.client,
      musician: proposal.musician,
      escrow_total_jpy: proposal.quote_total_jpy,
      status: 'active'
    )

    conversation = Conversation.create!(contract: contract)
    ConversationParticipant.create!(conversation: conversation, user: proposal.job.client)
    ConversationParticipant.create!(conversation: conversation, user: proposal.musician)

    success(proposal: proposal, contract: contract, conversation: conversation)
  end

  def actor_can_accept?
    actor.present? && proposal.job.client_id == actor.id
  end

  def job_contracted?
    proposal.job.contracted? || Contract.joins(:proposal).where(proposals: { job_id: proposal.job_id }).exists?
  end

  def success(proposal:, contract:, conversation:)
    Result.new(success?: true, proposal: proposal, contract: contract, conversation: conversation, status: :ok)
  end

  def failure(message, status)
    Result.new(success?: false, error: message, status: status)
  end
end
