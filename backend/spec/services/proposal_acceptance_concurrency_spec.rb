require 'rails_helper'

# 同じ案件・同じ提案への承諾が同時に走ったときに、契約が二重にできないことを確かめる。
# スレッドごとに別のDB接続を使うため、このファイルだけトランザクションでの巻き戻しを使わない。
RSpec.describe ProposalAcceptanceService, 'concurrent acceptance' do
  self.use_transactional_tests = false

  let!(:client) { User.create!(email: 'race-client@example.com', password: 'password123', is_client: true) }
  let!(:musician_x) { User.create!(email: 'race-musician-x@example.com', password: 'password123', is_musician: true) }
  let!(:musician_y) { User.create!(email: 'race-musician-y@example.com', password: 'password123', is_musician: true) }
  let!(:job) do
    Job.create!(client: client, title: 'Race job', description: 'desc', status: 'published', published_at: Time.current)
  end
  let!(:proposal_x) { create_proposal(musician_x) }
  let!(:proposal_y) { create_proposal(musician_y) }

  # 最初の書き込み（提案のupdate!）の直前で2スレッドを待ち合わせ、
  # 「両方が確認を通過してから書き込む」状況を毎回確実に作る。
  # 修正後は2本目がロック待ちで来ないため、1秒で待ち合わせをやめて進む。
  before do
    barrier = Concurrent::CyclicBarrier.new(2)
    allow_any_instance_of(Proposal).to receive(:update!).and_wrap_original do |original, *args|
      barrier.wait(1)
      original.call(*args)
    end
  end

  after do
    [ConversationParticipant, Conversation, Contract, Proposal, Job, User].each(&:delete_all)
  end

  def create_proposal(musician)
    Proposal.create!(job: job, musician: musician, quote_total_jpy: 50_000, delivery_days: 7, cover_message: 'hi')
  end

  # 各スレッドで承諾し、[結果, 例外] の組を返す
  def accept_concurrently(proposal_ids)
    proposal_ids.map do |proposal_id|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          [described_class.call(proposal: Proposal.find(proposal_id), actor: User.find(client.id)), nil]
        end
      rescue StandardError => e
        [nil, e]
      end
    end.map(&:value)
  end

  shared_examples 'only one contract' do |allowed_errors|
    it '契約は1件だけ作られ、もう一方は422で理由を返す' do
      outcomes = accept_concurrently(proposal_ids)
      results = outcomes.map(&:first).compact
      exceptions = outcomes.map(&:last).compact

      expect(exceptions).to be_empty
      expect(Contract.count).to eq(1)
      expect(Proposal.accepted.count).to eq(1)
      expect(results.count(&:success?)).to eq(1)

      failed = results.reject(&:success?)
      expect(failed.size).to eq(1)
      expect(failed.first.status).to eq(:unprocessable_entity)
      expect(allowed_errors).to include(failed.first.error)
    end
  end

  context '同じ案件の別々の提案を同時に承諾した場合' do
    let(:proposal_ids) { [proposal_x.id, proposal_y.id] }

    include_examples 'only one contract', ['案件は既に契約済みです', '契約が既に存在します']
  end

  context '同じ提案を同時に承諾した場合' do
    let(:proposal_ids) { [proposal_x.id, proposal_x.id] }

    include_examples 'only one contract', ['提案は既に承諾されています', '契約が既に存在します']
  end
end
